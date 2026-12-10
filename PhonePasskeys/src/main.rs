// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

use std::{
    collections::BTreeMap,
    io::{self, BufRead, Read, Write},
    time::Duration,
};

use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine};
use serde::{Deserialize, Serialize};
use serde_cbor_2::Value;
use webauthn_authenticator_rs::{
    cable::connect_cable_transport,
    ctap2::commands::{CBORCommand, GetAssertionRequest, MakeCredentialRequest},
    error::{CtapError, WebauthnCError},
    transport::Token,
    types::{CableRequestType, CableState, EnrollSampleStatus},
    ui::UiCallback,
};
use webauthn_rs_proto::{AllowCredentials, PubKeyCredParams, PublicKeyCredentialDescriptor, User};

const MAX_REQUEST_BYTES: u64 = 32 * 1024;
const MAX_RESPONSE_BYTES: usize = 16 * 1024;
const ES256: i64 = -7;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Request {
    rp_id: String,
    client_data_hash: String,
    #[serde(flatten)]
    ceremony: Ceremony,
}

#[derive(Deserialize)]
#[serde(
    tag = "operation",
    rename_all = "lowercase",
    rename_all_fields = "camelCase"
)]
enum Ceremony {
    Create {
        user: User,
        exclude_credentials: Vec<PublicKeyCredentialDescriptor>,
    },
    Get {
        allow_credentials: Vec<AllowCredentials>,
    },
}

#[derive(Serialize)]
#[serde(
    tag = "event",
    rename_all = "camelCase",
    rename_all_fields = "camelCase"
)]
enum Event {
    Qr {
        url: String,
    },
    Connected,
    AwaitingApproval,
    Registration {
        authenticator_data: String,
        public_key: String,
    },
    Assertion {
        id: String,
        authenticator_data: String,
        signature: String,
        user_handle: Option<String>,
    },
    Error {
        code: Failure,
    },
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
enum Failure {
    BluetoothPermission,
    BluetoothUnavailable,
    CredentialExcluded,
    NoCredential,
    RelayFailed,
    PhoneDisconnected,
    PhoneRejected,
    InvalidResponse,
    TimedOut,
    Unavailable,
}

impl From<WebauthnCError> for Failure {
    fn from(error: WebauthnCError) -> Self {
        match error {
            WebauthnCError::PermissionDenied => Self::BluetoothPermission,
            WebauthnCError::NoBluetoothAdapter | WebauthnCError::BluetoothError(_) => {
                Self::BluetoothUnavailable
            }
            WebauthnCError::Ctap(CtapError::Ctap2CredentialExcluded) => Self::CredentialExcluded,
            WebauthnCError::Ctap(CtapError::Ctap2NoCredentials) => Self::NoCredential,
            _ => Self::Unavailable,
        }
    }
}

fn send(event: Event) -> io::Result<()> {
    let mut output = io::stdout().lock();
    serde_json::to_writer(&mut output, &event)?;
    writeln!(output)?;
    output.flush()
}

#[derive(Debug)]
struct Browser;

impl UiCallback for Browser {
    fn request_pin(&self) -> Option<String> {
        None
    }

    fn request_touch(&self) {}
    fn processing(&self) {}
    fn fingerprint_enrollment_feedback(&self, _: u32, _: Option<EnrollSampleStatus>) {}
    fn cable_status_update(&self, _: CableState) {}

    fn cable_qr_code(&self, _: CableRequestType, url: String) {
        let _ = send(Event::Qr { url });
    }

    fn dismiss_qr_code(&self) {
        let _ = send(Event::Connected);
    }
}

#[tokio::main]
async fn main() -> io::Result<()> {
    // Only pass the browser the structured error category. A panic payload may contain peer data.
    std::panic::set_hook(Box::new(|_| {}));
    let Some(request) = read_request() else {
        return send(Event::Error {
            code: Failure::Unavailable,
        });
    };

    // The app holds the pipe open for the lifetime of the sheet. EOF revokes the request even
    // when the app is killed before it can signal the worker.
    std::thread::spawn(|| {
        let _ = io::stdin().read(&mut [0]);
        std::process::exit(0);
    });

    let result = match tokio::time::timeout(Duration::from_secs(300), exchange(request)).await {
        Ok(result) => result,
        Err(_) => Err(Failure::TimedOut),
    };
    send(result.unwrap_or_else(|code| Event::Error { code }))
}

fn read_request() -> Option<Request> {
    let mut line = Vec::new();
    io::stdin()
        .lock()
        .take(MAX_REQUEST_BYTES)
        .read_until(b'\n', &mut line)
        .ok()?;
    if line.last() != Some(&b'\n') {
        return None;
    }
    serde_json::from_slice(&line).ok()
}

async fn exchange(request: Request) -> Result<Event, Failure> {
    let client_data_hash = URL_SAFE_NO_PAD
        .decode(request.client_data_hash)
        .map_err(|_| Failure::Unavailable)?;
    if client_data_hash.len() != 32 {
        return Err(Failure::Unavailable);
    }
    let rp_id = request.rp_id;
    let kind = match request.ceremony {
        Ceremony::Create { .. } => CableRequestType::DiscoverableMakeCredential,
        Ceremony::Get { .. } => CableRequestType::GetAssertion,
    };
    let (mut transport, built_in_uv) =
        connect_cable_transport(kind, &Browser)
            .await
            .map_err(|error| match Failure::from(error) {
                Failure::Unavailable => Failure::RelayFailed,
                reason => reason,
            })?;
    send(Event::AwaitingApproval).map_err(|_| Failure::Unavailable)?;

    // The phone authenticates the person as part of the hybrid ceremony. The browser checks
    // the resulting UP and UV flags. Sending a CTAP PIN or UV negotiation would use up the
    // one command a phone accepts on this tunnel.
    match request.ceremony {
        Ceremony::Create {
            user,
            exclude_credentials,
        } => {
            let command = MakeCredentialRequest {
                client_data_hash,
                rp: webauthn_rs_proto::RelyingParty {
                    name: rp_id.clone(),
                    id: rp_id,
                },
                user,
                pub_key_cred_params: vec![PubKeyCredParams {
                    type_: "public-key".into(),
                    alg: ES256,
                }],
                exclude_list: exclude_credentials,
                options: Some(command_options(true, built_in_uv)),
                pin_uv_auth_param: None,
                pin_uv_auth_proto: None,
                enterprise_attest: None,
            };
            let response = transport
                .transmit(command, &Browser)
                .await
                .map_err(phone_response_error)?;
            let Some(Value::Bytes(auth_data)) = response.auth_data else {
                return Err(Failure::InvalidResponse);
            };
            let public_key = registration_public_key(&auth_data).ok_or(Failure::InvalidResponse)?;
            Ok(Event::Registration {
                authenticator_data: URL_SAFE_NO_PAD.encode(auth_data),
                public_key: URL_SAFE_NO_PAD.encode(public_key),
            })
        }
        Ceremony::Get { allow_credentials } => {
            let command = GetAssertionRequest {
                rp_id,
                client_data_hash,
                allow_list: allow_credentials,
                options: Some(command_options(false, built_in_uv)),
                pin_uv_auth_param: None,
                pin_uv_auth_proto: None,
            };
            let encoded = command.cbor().map_err(|_| Failure::Unavailable)?;
            let response = transport
                .transmit_raw(&encoded, &Browser)
                .await
                .map_err(phone_response_error)?;
            assertion(&response, &command.allow_list).ok_or(Failure::InvalidResponse)
        }
    }
}

fn command_options(creating: bool, built_in_uv: bool) -> BTreeMap<String, bool> {
    let mut options = BTreeMap::new();
    if creating {
        options.insert("rk".into(), true);
    } else {
        // WebKit explicitly requests user presence on an interactive getAssertion.
        options.insert("up".into(), true);
    }
    if built_in_uv {
        options.insert("uv".into(), true);
    }
    options
}

fn phone_response_error(error: WebauthnCError) -> Failure {
    match error {
        WebauthnCError::Closed | WebauthnCError::WebsocketError(_) => Failure::PhoneDisconnected,
        WebauthnCError::Cbor | WebauthnCError::MessageTooShort => Failure::InvalidResponse,
        WebauthnCError::Ctap(CtapError::Ctap2CredentialExcluded) => Failure::CredentialExcluded,
        WebauthnCError::Ctap(CtapError::Ctap2NoCredentials) => Failure::NoCredential,
        WebauthnCError::Ctap(_) | WebauthnCError::Cancelled => Failure::PhoneRejected,
        error => error.into(),
    }
}

fn registration_public_key(auth_data: &[u8]) -> Option<[u8; 65]> {
    if auth_data.len() > MAX_RESPONSE_BYTES || auth_data.get(32)? & 0x40 == 0 {
        return None;
    }
    // rpIdHash + flags + signCount + AAGUID + credentialIdLength + credentialId.
    let id_len = u16::from_be_bytes(auth_data.get(53..55)?.try_into().ok()?) as usize;
    let mut decoder = serde_cbor_2::Deserializer::from_slice(auth_data.get(55 + id_len..)?);
    let mut key = BTreeMap::<i32, Value>::deserialize(&mut decoder).ok()?;
    if key.remove(&1)? != Value::Integer(2)
        || key.remove(&3)? != Value::Integer(ES256.into())
        || key.remove(&-1)? != Value::Integer(1)
    {
        return None;
    }
    let Value::Bytes(x) = key.remove(&-2)? else {
        return None;
    };
    let Value::Bytes(y) = key.remove(&-3)? else {
        return None;
    };
    let mut public_key = [0; 65];
    public_key[0] = 4;
    public_key[1..33].copy_from_slice(x.get(..32).filter(|_| x.len() == 32)?);
    public_key[33..].copy_from_slice(y.get(..32).filter(|_| y.len() == 32)?);
    Some(public_key)
}

fn assertion(response: &[u8], allowed: &[AllowCredentials]) -> Option<Event> {
    if response.len() > MAX_RESPONSE_BYTES {
        return None;
    }
    let mut response: BTreeMap<u32, Value> = serde_cbor_2::from_slice(response).ok()?;
    let id = match response.remove(&1) {
        Some(Value::Map(mut credential)) => {
            if credential.remove(&Value::Text("type".into()))? != Value::Text("public-key".into()) {
                return None;
            }
            let Value::Bytes(id) = credential.remove(&Value::Text("id".into()))? else {
                return None;
            };
            id
        }
        None if allowed.len() == 1 => allowed[0].id.to_vec(),
        _ => return None,
    };
    if id.is_empty()
        || (!allowed.is_empty() && !allowed.iter().any(|entry| entry.id.as_slice() == id))
    {
        return None;
    }
    let Value::Bytes(auth_data) = response.remove(&2)? else {
        return None;
    };
    let Value::Bytes(signature) = response.remove(&3)? else {
        return None;
    };
    let user_handle = match response.remove(&4) {
        Some(Value::Map(mut user)) => {
            let Value::Bytes(id) = user.remove(&Value::Text("id".into()))? else {
                return None;
            };
            if !(1..=64).contains(&id.len()) {
                return None;
            }
            Some(URL_SAFE_NO_PAD.encode(id))
        }
        None if !allowed.is_empty() => None,
        _ => return None,
    };
    Some(Event::Assertion {
        id: URL_SAFE_NO_PAD.encode(id),
        authenticator_data: URL_SAFE_NO_PAD.encode(auth_data),
        signature: URL_SAFE_NO_PAD.encode(signature),
        user_handle,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hybrid_commands_request_built_in_verification_when_the_phone_advertises_it() {
        let registration = command_options(true, true);
        assert_eq!(
            registration,
            BTreeMap::from([("rk".into(), true), ("uv".into(), true)])
        );
        let sign_in = command_options(false, true);
        assert_eq!(
            sign_in,
            BTreeMap::from([("up".into(), true), ("uv".into(), true)])
        );
        assert_eq!(
            command_options(true, false),
            BTreeMap::from([("rk".into(), true)])
        );
        assert_eq!(
            command_options(false, false),
            BTreeMap::from([("up".into(), true)])
        );
    }

    #[test]
    fn sign_in_sends_webkits_explicit_user_presence_with_the_site_credential_and_uv() {
        let command = GetAssertionRequest {
            rp_id: "webauthn.io".into(),
            client_data_hash: vec![0; 32],
            allow_list: vec![AllowCredentials {
                type_: "public-key".into(),
                id: vec![0x12, 0x34].into(),
                transports: None,
            }],
            options: Some(command_options(false, true)),
            pin_uv_auth_param: None,
            pin_uv_auth_proto: None,
        };
        let expected = [
            &[0x02, 0xa4, 0x01, 0x6b][..],
            b"webauthn.io",
            &[0x02, 0x58, 0x20],
            &[0; 32],
            &[0x03, 0x81, 0xa2, 0x62, b'i', b'd', 0x42, 0x12, 0x34, 0x64],
            b"type",
            &[0x6a],
            b"public-key",
            &[0x05, 0xa2, 0x62, b'u', b'p', 0xf5, 0x62, b'u', b'v', 0xf5],
        ]
        .concat();
        assert_eq!(command.cbor().unwrap(), expected);
    }

    #[test]
    fn discoverable_assertion_preserves_the_user_handle_and_credential_id() {
        let entity = |pairs| Value::Map(BTreeMap::from(pairs));
        let response = BTreeMap::from([
            (
                1,
                entity([
                    (Value::Text("type".into()), Value::Text("public-key".into())),
                    (Value::Text("id".into()), Value::Bytes(vec![11])),
                ]),
            ),
            (2, Value::Bytes(vec![12])),
            (3, Value::Bytes(vec![13])),
            (
                4,
                Value::Map(BTreeMap::from([(
                    Value::Text("id".into()),
                    Value::Bytes(vec![14]),
                )])),
            ),
        ]);
        let bytes = serde_cbor_2::to_vec(&response).unwrap();
        assert!(matches!(
            assertion(&bytes, &[]),
            Some(Event::Assertion { id, user_handle: Some(user_handle), .. }) if id == "Cw" && user_handle == "Dg"
        ));
        let other = AllowCredentials {
            type_: "public-key".into(),
            id: vec![99].into(),
            transports: None,
        };
        assert!(assertion(&bytes, &[other]).is_none());
    }

    #[test]
    fn rejects_short_and_truncated_registration_data() {
        let mut data = vec![0; 55];
        data[32] = 0x40;
        data[54] = 1;
        assert!(registration_public_key(&data).is_none());
        assert!(registration_public_key(&data[..32]).is_none());
    }
}
