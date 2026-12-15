// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

extension BuiltInCapabilities {
    // MARK: - 24. x.dm.inbox.read@1

    public static let xDmInboxReadV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("x.dm.inbox.read@1"),
            summary: "Read X direct message conversations (inbox or message requests) using v1.1 DM REST with XChat Shadow DOM support for encrypted group threads.",
            allowedOrigins: ["https://x.com"],
            entryPathTemplate: "/i/chat",
            entryPathRules: [
                CapabilityEntryPathRule(
                    whenParamPresent: "tab",
                    whenParamEquals: "requests",
                    pathTemplate: "/i/chat/requests"
                )
            ],
            safety: .read,
            subjectProbe: xSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "maxItems",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of DM conversations to return (1-50).",
                    defaultValue: .int(20)
                ),
                CapabilityParamSpec(
                    name: "tab",
                    type: .string,
                    required: false,
                    summary: "Inbox slice to read: trusted, requests, or all.",
                    defaultValue: .string("trusted")
                ),
                CapabilityParamSpec(
                    name: "source",
                    type: .string,
                    required: false,
                    summary: "Read backend: auto (REST plus unlocked XChat), rest (v1.1 REST only), or xchat (Shadow DOM only).",
                    defaultValue: .string("auto")
                ),
            ],
            rung1: nil,
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(cssSelector: "body"),
                    settleMs: 1200,
                    timeoutMs: 10_000
                )
            ],
            rung2DomExtractorJS: xDmInboxDomExtractorJS
        ),
        moduleSource: xDmInboxModuleJS,
        fixtures: [
            CapabilityFixture(
                name: "rest_and_xchat_inbox_ok",
                mode: "project_dom",
                params: ["maxItems": .int(10), "tab": .string("trusted"), "source": .string("auto")],
                rawPayload: .object([
                    "viewerUserId": .string("100000001"),
                    "xchatIsRequests": .bool(false),
                    "xchatPinLocked": .bool(false),
                    "restStatus": .int(200),
                    "rest": .object([
                        "inbox_initial_state": .object([
                            "conversations": .object([
                                "100000001-200000002": .object([
                                    "conversation_id": .string("100000001-200000002"),
                                    "type": .string("ONE_TO_ONE"),
                                    "sort_timestamp": .string("1700000100000"),
                                    "sort_event_id": .string("9000000000000000002"),
                                    "last_read_event_id": .string("9000000000000000001"),
                                    "trusted": .bool(true),
                                    "read_only": .bool(false),
                                    "participants": .array([
                                        .object(["user_id": .string("100000001")]),
                                        .object(["user_id": .string("200000002")]),
                                    ]),
                                ])
                            ]),
                            "users": .object([
                                "100000001": .object([
                                    "id_str": .string("100000001"),
                                    "name": .string("Ada Lovelace"),
                                    "screen_name": .string("ada_lovelace"),
                                    "verified": .bool(false),
                                ]),
                                "200000002": .object([
                                    "id_str": .string("200000002"),
                                    "name": .string("Grace Hopper"),
                                    "screen_name": .string("grace_hopper"),
                                    "verified": .bool(true),
                                ]),
                            ]),
                            "entries": .array([
                                .object([
                                    "message": .object([
                                        "id": .string("9000000000000000002"),
                                        "time": .string("1700000100000"),
                                        "conversation_id": .string("100000001-200000002"),
                                        "message_data": .object([
                                            "id": .string("9000000000000000002"),
                                            "time": .string("1700000100000"),
                                            "sender_id": .string("200000002"),
                                            "recipient_id": .string("100000001"),
                                            "text": .string("Let us sync on the compiler release."),
                                        ]),
                                    ])
                                ])
                            ]),
                        ])
                    ]),
                    "xchatContainerFound": .bool(true),
                    "xchatItems": .array([
                        .object([
                            "conversationId": .string("g300000001"),
                            "title": .string("Systems Group"),
                            "timeLabel": .string("2h"),
                            "snippet": .string("Benchmarks are green"),
                            "unread": .bool(true),
                            "url": .string("https://x.com/i/chat/g300000001"),
                        ])
                    ]),
                ]),
                expectedInspectedCount: 2,
                expectedOutput: .object([
                    "xchatUnlocked": .bool(true),
                    "tab": .string("trusted"),
                    "items": .array([
                        .object([
                            "conversationId": .string("100000001-200000002"),
                            "type": .string("ONE_TO_ONE"),
                            "name": .string("Grace Hopper"),
                            "participants": .array([
                                .object([
                                    "id": .string("100000001"),
                                    "handle": .string("ada_lovelace"),
                                    "name": .string("Ada Lovelace"),
                                    "verified": .bool(false),
                                ]),
                                .object([
                                    "id": .string("200000002"),
                                    "handle": .string("grace_hopper"),
                                    "name": .string("Grace Hopper"),
                                    "verified": .bool(true),
                                ]),
                            ]),
                            "trusted": .bool(true),
                            "readOnly": .bool(false),
                            "unread": .bool(true),
                            "lastActivityMs": .int(1_700_000_100_000),
                            "lastMessage": .object([
                                "id": .string("9000000000000000002"),
                                "text": .string("Let us sync on the compiler release."),
                                "senderId": .string("200000002"),
                                "senderHandle": .string("grace_hopper"),
                                "timestampMs": .int(1_700_000_100_000),
                            ]),
                            "url": .string("https://x.com/i/chat/100000001-200000002"),
                            "source": .string("rest"),
                        ]),
                        .object([
                            "conversationId": .string("g300000001"),
                            "type": .string("GROUP_DM"),
                            "name": .string("Systems Group"),
                            "participants": .array([]),
                            "trusted": .bool(true),
                            "readOnly": .bool(false),
                            "unread": .bool(true),
                            "lastActivityMs": .null,
                            "lastMessage": .object([
                                "id": .string(""),
                                "text": .string("Benchmarks are green"),
                                "senderId": .string(""),
                                "senderHandle": .string(""),
                                "timestampMs": .null,
                                "timeLabel": .string("2h"),
                            ]),
                            "url": .string("https://x.com/i/chat/g300000001"),
                            "source": .string("xchat"),
                        ]),
                    ]),
                ])
            ),
            CapabilityFixture(
                name: "xchat_source_fails_closed_when_pin_locked",
                mode: "project_dom",
                params: ["source": .string("xchat")],
                rawPayload: .object([
                    "xchatPinLocked": .bool(true),
                    "xchatContainerFound": .bool(false),
                    "xchatItems": .array([]),
                ]),
                expectedOutput: .object([
                    "ok": .bool(false),
                    "reason": .string("xchat_pin_locked: Unlock your X Chat PIN in a visible Vapor Browser window first."),
                ])
            ),
            CapabilityFixture(
                name: "schema_drift_fails_closed",
                mode: "project_dom",
                params: ["tab": .string("requests"), "source": .string("auto")],
                rawPayload: .object([
                    "viewerUserId": .string("100000001"),
                    "xchatIsRequests": .bool(false),
                    "xchatPinLocked": .bool(false),
                    "restStatus": .int(500),
                    "rest": .null,
                    "xchatContainerFound": .bool(false),
                    "xchatItems": .array([]),
                ]),
                expectedOutput: .object([
                    "ok": .bool(false),
                    "reason": .string("x_dm_inbox_unavailable"),
                ])
            ),
        ]
    )

    // MARK: - 25. x.dm.thread.read@1

    public static let xDmThreadReadV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("x.dm.thread.read@1"),
            summary: "Read messages from an X direct message conversation using v1.1 DM REST with automatic XChat Shadow DOM fallback for encrypted threads.",
            allowedOrigins: ["https://x.com"],
            entryPathTemplate: "/i/chat/{{conversationId}}",
            safety: .read,
            subjectProbe: xSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "conversationId",
                    type: .string,
                    required: true,
                    summary: "Conversation identifier from x.dm.inbox.read@1 (for example 100000001-200000002 or g300000001)."
                ),
                CapabilityParamSpec(
                    name: "maxItems",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of messages to return (1-100).",
                    defaultValue: .int(25)
                ),
                CapabilityParamSpec(
                    name: "source",
                    type: .string,
                    required: false,
                    summary: "Read backend: auto (REST then XChat), rest, or xchat.",
                    defaultValue: .string("auto")
                ),
            ],
            rung1: nil,
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(cssSelector: "body"),
                    settleMs: 1200,
                    timeoutMs: 10_000
                )
            ],
            rung2DomExtractorJS: xDmThreadDomExtractorJS
        ),
        moduleSource: xDmThreadModuleJS,
        fixtures: [
            CapabilityFixture(
                name: "rest_thread_ok",
                mode: "project_dom",
                params: ["conversationId": .string("100000001-200000002"), "maxItems": .int(10), "source": .string("auto")],
                rawPayload: .object([
                    "conversationId": .string("100000001-200000002"),
                    "xchatPinLocked": .bool(false),
                    "restStatus": .int(200),
                    "rest": .object([
                        "conversation_timeline": .object([
                            "status": .string("AT_END"),
                            "users": .object([
                                "100000001": .object([
                                    "id_str": .string("100000001"),
                                    "name": .string("Ada Lovelace"),
                                    "screen_name": .string("ada_lovelace"),
                                    "verified": .bool(false),
                                ]),
                                "200000002": .object([
                                    "id_str": .string("200000002"),
                                    "name": .string("Grace Hopper"),
                                    "screen_name": .string("grace_hopper"),
                                    "verified": .bool(true),
                                ]),
                            ]),
                            "entries": .array([
                                .object([
                                    "message": .object([
                                        "id": .string("9000000000000000010"),
                                        "time": .string("1700000010000"),
                                        "conversation_id": .string("100000001-200000002"),
                                        "message_data": .object([
                                            "id": .string("9000000000000000010"),
                                            "time": .string("1700000010000"),
                                            "sender_id": .string("200000002"),
                                            "recipient_id": .string("100000001"),
                                            "text": .string("Ready for review?"),
                                            "edit_count": .int(0),
                                        ]),
                                    ])
                                ]),
                                .object([
                                    "message": .object([
                                        "id": .string("9000000000000000011"),
                                        "time": .string("1700000020000"),
                                        "conversation_id": .string("100000001-200000002"),
                                        "message_data": .object([
                                            "id": .string("9000000000000000011"),
                                            "time": .string("1700000020000"),
                                            "sender_id": .string("100000001"),
                                            "recipient_id": .string("200000002"),
                                            "text": .string("Yes, pushing now."),
                                            "edit_count": .int(0),
                                        ]),
                                    ])
                                ]),
                            ]),
                        ])
                    ]),
                    "xchat": .null,
                ]),
                expectedInspectedCount: 2,
                expectedOutput: .object([
                    "conversationId": .string("100000001-200000002"),
                    "status": .string("AT_END"),
                    "source": .string("rest"),
                    "participants": .array([
                        .object([
                            "id": .string("100000001"),
                            "handle": .string("ada_lovelace"),
                            "name": .string("Ada Lovelace"),
                            "verified": .bool(false),
                        ]),
                        .object([
                            "id": .string("200000002"),
                            "handle": .string("grace_hopper"),
                            "name": .string("Grace Hopper"),
                            "verified": .bool(true),
                        ]),
                    ]),
                    "messages": .array([
                        .object([
                            "id": .string("9000000000000000010"),
                            "text": .string("Ready for review?"),
                            "senderId": .string("200000002"),
                            "senderHandle": .string("grace_hopper"),
                            "senderName": .string("Grace Hopper"),
                            "timestampMs": .int(1_700_000_010_000),
                            "edited": .bool(false),
                        ]),
                        .object([
                            "id": .string("9000000000000000011"),
                            "text": .string("Yes, pushing now."),
                            "senderId": .string("100000001"),
                            "senderHandle": .string("ada_lovelace"),
                            "senderName": .string("Ada Lovelace"),
                            "timestampMs": .int(1_700_000_020_000),
                            "edited": .bool(false),
                        ]),
                    ]),
                ])
            ),
            CapabilityFixture(
                name: "xchat_group_thread_fallback_ok",
                mode: "project_dom",
                params: ["conversationId": .string("g300000001"), "maxItems": .int(10), "source": .string("auto")],
                rawPayload: .object([
                    "conversationId": .string("g300000001"),
                    "xchatPinLocked": .bool(false),
                    "restStatus": .int(0),
                    "rest": .null,
                    "xchat": .object([
                        "containerFound": .bool(true),
                        "pageMatchesConversation": .bool(true),
                        "headerName": .string("Systems Group"),
                        "headerHandle": .string(""),
                        "messages": .array([
                            .object([
                                "id": .string("msg-uuid-1"),
                                "text": .string("All checks green."),
                                "timestampLabel": .string("10:15 AM"),
                            ])
                        ]),
                    ]),
                ]),
                expectedInspectedCount: 1,
                expectedOutput: .object([
                    "conversationId": .string("g300000001"),
                    "status": .string("XCHAT_DOM"),
                    "source": .string("xchat"),
                    "headerName": .string("Systems Group"),
                    "headerHandle": .string(""),
                    "participants": .array([]),
                    "messages": .array([
                        .object([
                            "id": .string("msg-uuid-1"),
                            "text": .string("All checks green."),
                            "timestampLabel": .string("10:15 AM"),
                        ])
                    ]),
                ])
            ),
            CapabilityFixture(
                name: "xchat_group_thread_fails_closed_when_pin_locked",
                mode: "project_dom",
                params: ["conversationId": .string("g300000001"), "source": .string("auto")],
                rawPayload: .object([
                    "conversationId": .string("g300000001"),
                    "xchatPinLocked": .bool(true),
                    "restStatus": .int(0),
                    "rest": .null,
                    "xchat": .null,
                ]),
                expectedOutput: .object([
                    "ok": .bool(false),
                    "reason": .string("xchat_pin_locked: Unlock your X Chat PIN in a visible Vapor Browser window first."),
                ])
            ),
            CapabilityFixture(
                name: "xchat_thread_fails_closed_on_page_mismatch",
                mode: "project_dom",
                params: ["conversationId": .string("g300000001"), "source": .string("xchat")],
                rawPayload: .object([
                    "conversationId": .string("g300000001"),
                    "xchatPinLocked": .bool(false),
                    "restStatus": .int(0),
                    "rest": .null,
                    "xchat": .object([
                        "containerFound": .bool(true),
                        "pageMatchesConversation": .bool(false),
                        "headerName": .string("Different Group"),
                        "headerHandle": .string(""),
                        "messages": .array([
                            .object([
                                "id": .string("msg-wrong-1"),
                                "text": .string("Should never be returned."),
                                "timestampLabel": .string("10:15 AM"),
                            ])
                        ]),
                    ]),
                ]),
                expectedOutput: .object([
                    "ok": .bool(false),
                    "reason": .string("Active X Chat tab does not match the requested conversationId."),
                ])
            ),
        ]
    )

    // MARK: - 26. x.dm.send@1

    public static let xDmSendV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("x.dm.send@1"),
            summary: "Send an X direct message to an existing conversation or 1:1 recipient after preflight recipient verification and human confirmation.",
            allowedOrigins: ["https://x.com"],
            entryPathTemplate: "/i/chat",
            entryPathRules: [
                CapabilityEntryPathRule(
                    whenParamPresent: "conversationId",
                    pathTemplate: "/i/chat/{{conversationId}}"
                ),
                CapabilityEntryPathRule(
                    whenParamPresent: "recipientId",
                    pathTemplate: "/messages/compose?recipient_id={{recipientId}}"
                ),
            ],
            safety: .writeConfirmed,
            subjectProbe: xSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "text",
                    type: .string,
                    required: true,
                    summary: "Direct message text to send (1-10000 characters)."
                ),
                CapabilityParamSpec(
                    name: "conversationId",
                    type: .string,
                    required: false,
                    summary: "Target conversation ID (for example 100000001-200000002 or g300000001). Provide exactly one of conversationId, recipientHandle, or recipientId."
                ),
                CapabilityParamSpec(
                    name: "recipientHandle",
                    type: .string,
                    required: false,
                    summary: "Target X handle (with or without @) for a 1:1 DM. Resolved and verified via DM permissions before confirmation."
                ),
                CapabilityParamSpec(
                    name: "recipientId",
                    type: .string,
                    required: false,
                    summary: "Target numeric X user ID for a 1:1 DM."
                ),
            ],
            rung1: nil,
            rung2Steps: [
                CapabilityUIStep(
                    kind: .navigate,
                    pathTemplate: "/messages/compose?recipient_id={{resolvedRecipientId}}",
                    settleMs: 1200,
                    whenParam: "needsComposeNavigate",
                    whenEquals: "true"
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        testId: "dm-composer-textarea",
                        scopeSelector: "div[data-testid='xchatEmbedRoute']"
                    ),
                    settleMs: 300,
                    timeoutMs: 15_000
                ),
                CapabilityUIStep(
                    kind: .attachFiles,
                    locator: SemanticLocator(
                        testId: "dm-composer-file-input",
                        scopeSelector: "div[data-testid='xchatEmbedRoute']"
                    ),
                    value: "div[data-testid='xchatEmbedRoute'] >>> [data-testid='dm-composer-container'] img[src^='blob:'], div[data-testid='xchatEmbedRoute'] >>> [data-testid='dm-composer-container'] video, div[data-testid='xchatEmbedRoute'] >>> [data-testid='dm-composer-container'] [data-testid*='attachment-preview']",
                    settleMs: 500,
                    timeoutMs: 25_000,
                    onlyWhenAttachmentsPresent: true
                ),
                CapabilityUIStep(
                    kind: .fill,
                    locator: SemanticLocator(
                        testId: "dm-composer-textarea",
                        scopeSelector: "div[data-testid='xchatEmbedRoute']"
                    ),
                    paramName: "text",
                    settleMs: 350
                ),
                CapabilityUIStep(
                    kind: .press,
                    locator: SemanticLocator(
                        testId: "dm-composer-textarea",
                        scopeSelector: "div[data-testid='xchatEmbedRoute']"
                    ),
                    value: "Enter",
                    settleMs: 1600
                ),
            ],
            writePreflightDomJS: xDmSendPreflightDomJS,
            writeReadbackDomJS: xDmSendReadbackDomJS,
            allowsAttachments: true
        ),
        moduleSource: xDmSendModuleJS,
        fixtures: [
            CapabilityFixture(
                name: "preflight_resolves_recipient_handle",
                mode: "verify_preflight",
                params: ["recipientHandle": .string("@grace_hopper"), "text": .string("Hello Grace")],
                rawPayload: .object([
                    "dom": .object([
                        "xchatPinLocked": .bool(false),
                        "xchatMounted": .bool(true),
                        "targetKind": .string("recipientHandle"),
                        "canDm": .bool(true),
                        "resolvedRecipientId": .string("200000002"),
                        "recipientHandle": .string("grace_hopper"),
                        "recipientName": .string("Grace Hopper"),
                        "composerFound": .bool(true),
                    ])
                ]),
                expectedOutput: .object([
                    "ok": .bool(true),
                    "resolved": .object([
                        "resolvedRecipientId": .string("200000002"),
                        "needsComposeNavigate": .string("true"),
                        "recipientHandle": .string("grace_hopper"),
                    ]),
                    "summaryDetail": .string("DM to @grace_hopper (Grace Hopper)"),
                ])
            ),
            CapabilityFixture(
                name: "preflight_blocks_when_can_dm_false",
                mode: "verify_preflight",
                params: ["recipientHandle": .string("locked_user"), "text": .string("Hello")],
                rawPayload: .object([
                    "dom": .object([
                        "xchatPinLocked": .bool(false),
                        "xchatMounted": .bool(true),
                        "targetKind": .string("recipientHandle"),
                        "canDm": .bool(false),
                        "resolvedRecipientId": .string("300000003"),
                        "recipientHandle": .string("locked_user"),
                        "recipientName": .string("Locked User"),
                    ])
                ]),
                expectedOutput: .object([
                    "ok": .bool(false),
                    "reason": .string("Recipient @locked_user does not accept direct messages from this viewer."),
                ])
            ),
            CapabilityFixture(
                name: "preflight_blocks_pin_locked_xchat",
                mode: "verify_preflight",
                params: ["conversationId": .string("100000001-200000002"), "text": .string("Hello")],
                rawPayload: .object([
                    "dom": .object([
                        "xchatPinLocked": .bool(true),
                        "targetKind": .string("conversationId"),
                        "pageMatchesConversation": .bool(false),
                    ])
                ]),
                expectedOutput: .object([
                    "ok": .bool(false),
                    "reason": .string("X Chat is locked behind a PIN. Open https://x.com/i/chat in Vapor Browser, run show to unlock your PIN, then retry."),
                ])
            ),
            CapabilityFixture(
                name: "preflight_blocks_conflicting_targets",
                mode: "verify_preflight",
                params: [
                    "conversationId": .string("100000001-200000002"),
                    "recipientHandle": .string("grace_hopper"),
                    "text": .string("Hello"),
                ],
                rawPayload: .object([
                    "dom": .object(["xchatPinLocked": .bool(false)])
                ]),
                expectedOutput: .object([
                    "ok": .bool(false),
                    "reason": .string("Provide exactly one of conversationId, recipientHandle, or recipientId."),
                ])
            ),
            CapabilityFixture(
                name: "readback_applied_when_message_visible_and_composer_cleared",
                mode: "verify_readback",
                params: ["conversationId": .string("100000001-200000002"), "text": .string("Hello Grace")],
                rawPayload: .object([
                    "domReadback": .object([
                        "url": .string("https://x.com/i/chat/100000001-200000002"),
                        "conversationId": .string("100000001-200000002"),
                        "messageFound": .bool(true),
                        "lastMessageId": .string("msg-uuid-42"),
                        "composerPresent": .bool(true),
                        "composerCleared": .bool(true),
                        "errorAlert": .string(""),
                    ])
                ]),
                expectedOutput: .object([
                    "status": .string("applied"),
                    "output": .object([
                        "sent": .bool(true),
                        "conversationId": .string("100000001-200000002"),
                        "messageId": .string("msg-uuid-42"),
                        "url": .string("https://x.com/i/chat/100000001-200000002"),
                    ]),
                ])
            ),
            CapabilityFixture(
                name: "readback_unknown_on_conflicting_alert_and_message_found",
                mode: "verify_readback",
                params: ["conversationId": .string("100000001-200000002"), "text": .string("Hello Grace")],
                rawPayload: .object([
                    "domReadback": .object([
                        "url": .string("https://x.com/i/chat/100000001-200000002"),
                        "conversationId": .string("100000001-200000002"),
                        "messageFound": .bool(true),
                        "lastMessageId": .string("msg-uuid-42"),
                        "composerPresent": .bool(true),
                        "composerCleared": .bool(true),
                        "errorAlert": .string("Transient network warning"),
                    ])
                ]),
                expectedOutput: .object([
                    "status": .string("unknown"),
                    "output": .null,
                    "reason": .string("X Chat reported an error while positive send signals were also observed: Transient network warning"),
                ])
            ),
            CapabilityFixture(
                name: "readback_unknown_when_message_found_but_composer_not_cleared",
                mode: "verify_readback",
                params: ["conversationId": .string("100000001-200000002"), "text": .string("Hello")],
                rawPayload: .object([
                    "domReadback": .object([
                        "url": .string("https://x.com/i/chat/100000001-200000002"),
                        "conversationId": .string("100000001-200000002"),
                        "messageFound": .bool(true),
                        "lastMessageId": .string("msg-stale-1"),
                        "composerPresent": .bool(true),
                        "composerCleared": .bool(false),
                        "errorAlert": .string(""),
                    ])
                ]),
                expectedOutput: .object([
                    "status": .string("unknown"),
                    "output": .null,
                    "reason": .string("Matching message text was seen in the thread, but the composer did not clear after sending."),
                ])
            ),
        ]
    )

    // MARK: - X DM Shared Page & QuickJS Helpers

    /// Shared in-page helper reading X's public web client ID dynamically from the already-loaded `main.*.js` bundle
    /// in memory without storing any bearer literal in source or returning it in output.
    private static let xDmPageApiHelperJS: String = #"""
    const readCookie = (name) => {
      const m = document.cookie.match(new RegExp('(?:^|;\\s*)' + name + '=([^;]+)'));
      if (!m || !m[1]) return '';
      let raw = m[1];
      if (raw.length >= 2 && raw.startsWith('"') && raw.endsWith('"')) {
        raw = raw.slice(1, -1);
      }
      try { return decodeURIComponent(raw); } catch (_) { return raw; }
    };
    const resolveXPublicClientHeader = async () => {
      try {
        const scripts = Array.from(document.querySelectorAll('script[src]'))
          .map((s) => s.src || '')
          .filter((u) => /^https:\/\/abs\.twimg\.com\/responsive-web\/client-web\/main\.[a-z0-9]+\.js/i.test(u));
        for (const src of scripts.slice(0, 3)) {
          const resp = await fetch(src, { credentials: 'omit' });
          if (!resp.ok) continue;
          const body = await resp.text();
          const match = body.match(/Bearer\s+(AAAAA[A-Za-z0-9%_=-]{60,160})/)
            || body.match(/["'`](AAAAA[A-Za-z0-9%_=-]{60,160})["'`]/);
          if (match && match[1]) {
            return 'Bearer ' + match[1];
          }
        }
      } catch (_) {}
      return '';
    };
    const buildXApiHeaders = async () => {
      const ct0 = readCookie('ct0');
      const auth = await resolveXPublicClientHeader();
      if (!ct0 || !auth) return null;
      return {
        'authorization': auth,
        'x-csrf-token': ct0,
        'x-twitter-auth-type': 'OAuth2Session',
        'x-twitter-active-user': 'yes',
        'accept': '*/*'
      };
    };
    const isXChatPinLocked = () => {
      const p = String(location.pathname || '').toLowerCase();
      if (p.includes('/i/chat/pin')) return true;
      const embed = document.querySelector('[data-testid="xchatEmbedRoute"]');
      const sr = embed && embed.shadowRoot;
      if (sr && sr.querySelector('input[autocomplete="one-time-code"], [data-testid*="pin-input"], [data-testid*="passcode"]')) {
        return true;
      }
      return false;
    };
    const normalizeConversationId = (raw) => {
      const s = String(raw || '').trim();
      if (!s) return '';
      if (/^g[0-9]{1,32}$/.test(s)) return s;
      const normalized = s.replace(/:/g, '-');
      if (/^[0-9]{1,32}-[0-9]{1,32}$/.test(normalized)) return normalized;
      if (/^[0-9]{1,32}$/.test(normalized)) return normalized;
      return '';
    };
    const isVisibleEl = (el) => {
      if (!el || el.nodeType !== 1) return false;
      const st = window.getComputedStyle(el);
      if (!st || st.display === 'none' || st.visibility === 'hidden') return false;
      const r = el.getBoundingClientRect();
      return r.width > 0 && r.height > 0;
    };
    """#

    private static let xDmSharedModuleJS: String = #"""
    function normalizeConvId(raw) {
      const s = String(raw || '').trim();
      if (!s) return '';
      if (/^g[0-9]{1,32}$/.test(s)) return s;
      const dash = s.replace(/:/g, '-');
      if (/^[0-9]{1,32}-[0-9]{1,32}$/.test(dash)) return dash;
      if (/^[0-9]{1,32}$/.test(dash)) return dash;
      return '';
    }
    function normalizeHandle(raw) {
      let s = String(raw || '').trim();
      if (!s) return '';
      s = s.replace(/^https?:\/\/(?:www\.)?(?:x|twitter)\.com\//i, '');
      s = s.replace(/^@+/, '');
      s = s.split(/[/?#]/)[0] || '';
      return /^[A-Za-z0-9_]{1,30}$/.test(s) ? s : '';
    }
    function parseTsMs(raw) {
      const n = Number(raw);
      return Number.isFinite(n) && n > 0 ? Math.floor(n) : null;
    }
    function mapRestUser(u) {
      if (!u || typeof u !== 'object') return null;
      const id = String(u.id_str || u.id || '').trim();
      if (!id) return null;
      return {
        id,
        handle: String(u.screen_name || '').trim(),
        name: String(u.name || '').trim(),
        verified: Boolean(u.verified || u.is_blue_verified)
      };
    }
    """#

    // MARK: - X DM Inbox Extractor & Transform

    private static let xDmInboxDomExtractorJS: String = xDmPageApiHelperJS + #"""
    const sourceParam = String((params && params.source) || 'auto').trim().toLowerCase();
    const wantRest = sourceParam !== 'xchat';
    const wantXChat = sourceParam === 'xchat' || sourceParam === 'auto';

    const slimRestUser = (u) => {
      if (!u || typeof u !== 'object') return null;
      const id = String(u.id_str || u.id || '').trim();
      if (!id) return null;
      return {
        id_str: id,
        name: String(u.name || ''),
        screen_name: String(u.screen_name || ''),
        verified: Boolean(u.verified || u.is_blue_verified)
      };
    };
    const slimRestEntry = (entry) => {
      const msg = entry && entry.message;
      const md = msg && msg.message_data;
      if (!msg || !md) return null;
      return {
        message: {
          id: String(msg.id || ''),
          time: String(msg.time || ''),
          conversation_id: String(msg.conversation_id || ''),
          message_data: {
            id: String(md.id || msg.id || ''),
            time: String(md.time || msg.time || ''),
            sender_id: String(md.sender_id || ''),
            recipient_id: String(md.recipient_id || ''),
            text: String(md.text || '').slice(0, 4000),
            edit_count: Number(md.edit_count || 0)
          }
        }
      };
    };

    let restStatus = 0;
    let rest = null;
    if (wantRest) {
      const headers = await buildXApiHeaders();
      if (headers) {
        try {
          const r = await fetch(
            '/i/api/1.1/dm/inbox_initial_state.json?nsfw_filtering_enabled=false&filter_low_quality=false&include_quality=all&include_groups=true&include_inbox_timelines=true&tweet_mode=extended',
            { credentials: 'include', headers }
          );
          restStatus = r.status;
          if (r.ok) {
            const full = await r.json().catch(() => null);
            const st = full && full.inbox_initial_state;
            if (st && typeof st === 'object') {
              const slimConvs = {};
              const neededUserIds = new Set();
              if (st.conversations && typeof st.conversations === 'object') {
                for (const cid of Object.keys(st.conversations)) {
                  const c = st.conversations[cid];
                  if (!c || typeof c !== 'object') continue;
                  const parts = Array.isArray(c.participants)
                    ? c.participants.map((p) => {
                        const uid = String((p && p.user_id) || '').trim();
                        if (uid) neededUserIds.add(uid);
                        return { user_id: uid };
                      }).filter((p) => p.user_id)
                    : [];
                  slimConvs[cid] = {
                    conversation_id: String(c.conversation_id || cid),
                    type: String(c.type || ''),
                    name: String(c.name || ''),
                    sort_timestamp: String(c.sort_timestamp || ''),
                    sort_event_id: String(c.sort_event_id || ''),
                    last_read_event_id: String(c.last_read_event_id || ''),
                    trusted: c.trusted !== false,
                    read_only: Boolean(c.read_only),
                    participants: parts
                  };
                }
              }
              const slimEntries = [];
              if (Array.isArray(st.entries)) {
                for (const e of st.entries) {
                  const se = slimRestEntry(e);
                  if (!se) continue;
                  if (se.message.message_data.sender_id) neededUserIds.add(se.message.message_data.sender_id);
                  slimEntries.push(se);
                }
              }
              const slimUsers = {};
              if (st.users && typeof st.users === 'object') {
                for (const uid of neededUserIds) {
                  const su = slimRestUser(st.users[uid]);
                  if (su) slimUsers[su.id_str] = su;
                }
              }
              rest = {
                inbox_initial_state: {
                  conversations: slimConvs,
                  users: slimUsers,
                  entries: slimEntries
                }
              };
            }
          }
        } catch (_) {}
      }
    }

    const xchatPinLocked = isXChatPinLocked();
    let xchatContainerFound = false;
    const xchatItems = [];

    if (wantXChat && !xchatPinLocked) {
      const maxPolls = sourceParam === 'xchat' ? 24 : 8;
      let sr = null;
      for (let i = 0; i < maxPolls; i += 1) {
        const embed = document.querySelector('[data-testid="xchatEmbedRoute"]');
        sr = embed && embed.shadowRoot;
        if (sr && (sr.querySelector('[data-testid^="dm-conversation-item-"]') || sr.querySelector('[data-testid="dm-inbox-panel"]'))) {
          if (sr.querySelector('[data-testid^="dm-conversation-item-"]') || i >= 4) break;
        }
        await new Promise((res) => setTimeout(res, 250));
      }
      if (sr) {
        const panel = sr.querySelector('[data-testid="dm-inbox-panel"]') || sr.querySelector('[data-testid="dm-conversation-scroller"]');
        xchatContainerFound = Boolean(panel);
        const rows = Array.from(sr.querySelectorAll('[data-testid^="dm-conversation-item-"]'));
        for (const row of rows) {
          const rawTestId = String(row.getAttribute('data-testid') || '');
          const idRaw = rawTestId.replace(/^dm-conversation-item-/, '');
          const link = row.closest('a[href]') || row.querySelector('a[href]');
          const href = link ? String(link.getAttribute('href') || '') : '';
          const hrefIdMatch = href.match(/\/i\/chat\/([^/?#]+)/);
          const conversationId = normalizeConversationId((hrefIdMatch && hrefIdMatch[1]) || idRaw);
          if (!conversationId) continue;
          const lines = String(row.innerText || '')
            .split(/\n+/)
            .map((s) => s.trim())
            .filter(Boolean);
          let title = lines[0] || '';
          let timeLabel = '';
          let snippet = '';
          if (lines.length >= 3) {
            timeLabel = lines[1];
            snippet = lines.slice(2).join(' ');
          } else if (lines.length === 2) {
            if (/^(\d+[smhdw]|\d+:\d+|Yesterday|Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)/i.test(lines[1])) {
              timeLabel = lines[1];
            } else {
              snippet = lines[1];
            }
          }
          const unread = Boolean(
            row.querySelector('[data-testid*="unread"], [aria-label*="unread" i]')
            || String(row.getAttribute('aria-label') || '').toLowerCase().includes('unread')
          );
          const fullUrl = 'https://x.com/i/chat/' + encodeURIComponent(conversationId);
          xchatItems.push({
            conversationId,
            title,
            timeLabel,
            snippet,
            unread,
            url: fullUrl
          });
        }
      }
    }

    const twidCookie = readCookie('twid');
    const viewerMatch = twidCookie.match(/u=(\d+)/);
    const viewerUserId = viewerMatch ? viewerMatch[1] : '';
    const xchatIsRequests = String(location.pathname || '').toLowerCase().includes('/requests');

    return {
      url: location.href,
      viewerUserId,
      xchatIsRequests,
      xchatPinLocked,
      restStatus,
      rest,
      xchatContainerFound,
      xchatItems
    };
    """#

    private static let xDmInboxModuleJS: String = xDmSharedModuleJS + #"""
    export function transform(envelope) {
      if (!envelope || envelope.mode !== 'project_dom') {
        return { ok: false, reason: 'unsupported_mode' };
      }
      const params = envelope.params || {};
      const parsedMax = Number(params.maxItems);
      const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) && parsedMax > 0 ? Math.floor(parsedMax) : 20, 50));
      const tab = String(params.tab || 'trusted').trim().toLowerCase();
      const sourceParam = String(params.source || 'auto').trim().toLowerCase();
      if (!['trusted', 'requests', 'all'].includes(tab)) {
        return { ok: false, reason: 'tab must be trusted, requests, or all.' };
      }
      if (!['auto', 'rest', 'xchat'].includes(sourceParam)) {
        return { ok: false, reason: 'source must be auto, rest, or xchat.' };
      }

      const raw = envelope.payload || {};
      const xchatPinLocked = raw.xchatPinLocked === true;
      if (sourceParam === 'xchat' && xchatPinLocked) {
        return {
          ok: false,
          reason: 'xchat_pin_locked: Unlock your X Chat PIN in a visible Vapor Browser window first.'
        };
      }

      const byId = new Map();
      let sawRest = false;
      let sawXChat = false;

      const state = raw.rest && raw.rest.inbox_initial_state;
      if (sourceParam !== 'xchat' && state && typeof state === 'object' && state.conversations && typeof state.conversations === 'object') {
        sawRest = true;
        const usersById = {};
        if (state.users && typeof state.users === 'object') {
          for (const k of Object.keys(state.users)) {
            const mapped = mapRestUser(state.users[k]);
            if (mapped) usersById[mapped.id] = mapped;
          }
        }
        const latestMsgByConv = {};
        const entries = Array.isArray(state.entries) ? state.entries : [];
        for (const entry of entries) {
          const msg = entry && entry.message;
          const md = msg && msg.message_data;
          if (!msg || !md) continue;
          const cid = normalizeConvId(msg.conversation_id);
          if (!cid) continue;
          const ts = parseTsMs(md.time || msg.time) || 0;
          const prev = latestMsgByConv[cid];
          if (!prev || ts >= (prev.timestampMs || 0)) {
            const senderId = String(md.sender_id || '').trim();
            const sender = usersById[senderId];
            latestMsgByConv[cid] = {
              id: String(md.id || msg.id || '').trim(),
              text: String(md.text || ''),
              senderId,
              senderHandle: sender ? sender.handle : '',
              timestampMs: parseTsMs(md.time || msg.time)
            };
          }
        }

        const convs = Object.values(state.conversations);
        convs.sort((a, b) => (parseTsMs(b && b.sort_timestamp) || 0) - (parseTsMs(a && a.sort_timestamp) || 0));
        for (const c of convs) {
          if (!c || typeof c !== 'object') continue;
          const cid = normalizeConvId(c.conversation_id);
          if (!cid) continue;
          const isTrusted = c.trusted !== false;
          if (tab === 'trusted' && !isTrusted) continue;
          if (tab === 'requests' && isTrusted) continue;
          const participants = [];
          const rawParts = Array.isArray(c.participants) ? c.participants : [];
          for (const p of rawParts) {
            const uid = String((p && p.user_id) || '').trim();
            if (!uid) continue;
            const u = usersById[uid];
            participants.push(u || { id: uid, handle: '', name: '', verified: false });
          }
          const sortEv = String(c.sort_event_id || '').trim();
          const lastReadEv = String(c.last_read_event_id || '').trim();
          let unread = false;
          if (sortEv && lastReadEv && /^[0-9]+$/.test(sortEv) && /^[0-9]+$/.test(lastReadEv)) {
            unread = sortEv.length !== lastReadEv.length
              ? sortEv.length > lastReadEv.length
              : sortEv > lastReadEv;
          } else if (sortEv && !lastReadEv) {
            unread = true;
          }
          const convType = String(c.type || (cid.startsWith('g') ? 'GROUP_DM' : 'ONE_TO_ONE'));
          const lastMessage = latestMsgByConv[cid] || null;
          const viewerUserId = String(raw.viewerUserId || '').trim();
          let displayName = String(c.name || '').trim();
          if (!displayName && participants.length > 0) {
            const other = (viewerUserId ? participants.find((p) => p.id !== viewerUserId) : null)
              || participants.find((p) => lastMessage && p.id === lastMessage.senderId)
              || participants[participants.length - 1];
            displayName = (other && (other.name || (other.handle ? '@' + other.handle : ''))) || cid;
          }
          byId.set(cid, {
            conversationId: cid,
            type: convType,
            name: displayName,
            participants,
            trusted: isTrusted,
            readOnly: Boolean(c.read_only),
            unread,
            lastActivityMs: parseTsMs(c.sort_timestamp),
            lastMessage,
            url: 'https://x.com/i/chat/' + encodeURIComponent(cid),
            source: 'rest'
          });
        }
      }

      if (sourceParam !== 'rest' && raw.xchatContainerFound === true) {
        sawXChat = true;
        const xchatTrusted = typeof raw.xchatIsRequests === 'boolean' ? !raw.xchatIsRequests : (tab !== 'requests');
        const xItems = Array.isArray(raw.xchatItems) ? raw.xchatItems : [];
        for (const item of xItems) {
          if (tab === 'trusted' && !xchatTrusted) continue;
          if (tab === 'requests' && xchatTrusted) continue;
          const cid = normalizeConvId(item && item.conversationId);
          if (!cid || byId.has(cid)) continue;
          const isGroup = cid.startsWith('g');
          byId.set(cid, {
            conversationId: cid,
            type: isGroup ? 'GROUP_DM' : 'ONE_TO_ONE',
            name: String((item && item.title) || cid),
            participants: [],
            trusted: xchatTrusted,
            readOnly: false,
            unread: Boolean(item && item.unread),
            lastActivityMs: null,
            lastMessage: {
              id: '',
              text: String((item && item.snippet) || ''),
              senderId: '',
              senderHandle: '',
              timestampMs: null,
              timeLabel: String((item && item.timeLabel) || '')
            },
            url: 'https://x.com/i/chat/' + encodeURIComponent(cid),
            source: 'xchat'
          });
        }
      }

      if (!sawRest && !sawXChat) {
        if (sourceParam !== 'rest' && xchatPinLocked) {
          return {
            ok: false,
            reason: 'xchat_pin_locked: Unlock your X Chat PIN in a visible Vapor Browser window first.'
          };
        }
        return { ok: false, reason: 'x_dm_inbox_unavailable' };
      }

      const restItems = [];
      const xchatOnlyItems = [];
      for (const item of byId.values()) {
        if (item.source === 'xchat') {
          xchatOnlyItems.push(item);
        } else {
          restItems.push(item);
        }
      }
      const reservedXChat = (restItems.length === 0)
        ? maxItems
        : (maxItems >= 2 ? Math.min(xchatOnlyItems.length, Math.max(1, Math.floor(maxItems / 3))) : 0);
      const keptRest = restItems.slice(0, Math.max(0, maxItems - reservedXChat));
      const keptXChat = xchatOnlyItems.slice(0, Math.max(0, maxItems - keptRest.length));
      const items = keptRest.concat(keptXChat).slice(0, maxItems);
      return {
        ok: true,
        inspectedCount: items.length,
        output: {
          xchatUnlocked: !xchatPinLocked,
          tab,
          items
        }
      };
    }
    """#

    // MARK: - X DM Thread Extractor & Transform

    private static let xDmThreadDomExtractorJS: String = xDmPageApiHelperJS + #"""
    const conversationId = normalizeConversationId(params && params.conversationId);
    const sourceParam = String((params && params.source) || 'auto').trim().toLowerCase();
    const isGroupXChat = conversationId.startsWith('g');
    const wantRest = Boolean(conversationId) && !isGroupXChat && sourceParam !== 'xchat';

    let restStatus = 0;
    let rest = null;
    if (wantRest) {
      const headers = await buildXApiHeaders();
      if (headers) {
        try {
          const r = await fetch(
            '/i/api/1.1/dm/conversation/' + encodeURIComponent(conversationId) + '.json?include_groups=true&context=FETCH_DM_CONVERSATION&tweet_mode=extended',
            { credentials: 'include', headers }
          );
          restStatus = r.status;
          if (r.ok) {
            const full = await r.json().catch(() => null);
            const ct = full && full.conversation_timeline;
            if (ct && typeof ct === 'object') {
              const slimUsers = {};
              if (ct.users && typeof ct.users === 'object') {
                for (const k of Object.keys(ct.users)) {
                  const u = ct.users[k];
                  if (!u || typeof u !== 'object') continue;
                  const id = String(u.id_str || u.id || k).trim();
                  if (!id) continue;
                  slimUsers[id] = {
                    id_str: id,
                    name: String(u.name || ''),
                    screen_name: String(u.screen_name || ''),
                    verified: Boolean(u.verified || u.is_blue_verified)
                  };
                }
              }
              const slimEntries = [];
              if (Array.isArray(ct.entries)) {
                for (const entry of ct.entries) {
                  const msg = entry && entry.message;
                  const md = msg && msg.message_data;
                  if (!msg || !md) continue;
                  slimEntries.push({
                    message: {
                      id: String(msg.id || ''),
                      time: String(msg.time || ''),
                      conversation_id: String(msg.conversation_id || conversationId),
                      message_data: {
                        id: String(md.id || msg.id || ''),
                        time: String(md.time || msg.time || ''),
                        sender_id: String(md.sender_id || ''),
                        recipient_id: String(md.recipient_id || ''),
                        text: String(md.text || '').slice(0, 10000),
                        edit_count: Number(md.edit_count || 0)
                      }
                    }
                  });
                }
              }
              rest = {
                conversation_timeline: {
                  status: String(ct.status || 'UNKNOWN'),
                  users: slimUsers,
                  entries: slimEntries
                }
              };
            }
          }
        } catch (_) {}
      }
    }

    const restEntries = rest && rest.conversation_timeline && Array.isArray(rest.conversation_timeline.entries)
      ? rest.conversation_timeline.entries
      : [];
    const xchatPinLocked = isXChatPinLocked();
    const needXChat = sourceParam === 'xchat' || isGroupXChat || (sourceParam === 'auto' && restEntries.length === 0);

    let xchat = null;
    if (needXChat && !xchatPinLocked) {
      let sr = null;
      for (let i = 0; i < 28; i += 1) {
        const embed = document.querySelector('[data-testid="xchatEmbedRoute"]');
        sr = embed && embed.shadowRoot;
        if (sr) {
          const list = sr.querySelector('[data-testid="dm-message-list"]');
          const msgs = sr.querySelectorAll('[data-testid^="message-text-"]');
          const loading = sr.querySelector('[data-testid="dm-message-list-loading-indicator"]');
          if (list && (msgs.length > 0 || (!loading && i >= 6))) break;
        }
        await new Promise((res) => setTimeout(res, 250));
      }
      if (sr) {
        const panel = sr.querySelector('[data-testid="dm-conversation-panel"]') || sr;
        const list = panel.querySelector('[data-testid="dm-message-list"]');
        const headerEl = panel.querySelector('[data-testid="dm-conversation-username"]')
          || panel.querySelector('[data-testid="dm-conversation-header"]');
        const headerName = headerEl ? String(headerEl.innerText || '').split(/\n+/)[0].trim() : '';
        let headerHandle = '';
        const profileLink = panel.querySelector('a[href^="https://x.com/"], a[href^="/"]');
        if (profileLink) {
          const href = String(profileLink.getAttribute('href') || '');
          const hm = href.match(/(?:^https?:\/\/(?:www\.)?x\.com)?\/([A-Za-z0-9_]{1,30})(?:\/|$|\?)/);
          if (hm && hm[1] && !['i', 'home', 'messages', 'explore', 'notifications'].includes(hm[1].toLowerCase())) {
            headerHandle = hm[1];
          }
        }
        const scroller = panel.querySelector('[data-testid="dm-message-scroller"]') || list || panel;
        const indexedRows = Array.from(scroller.querySelectorAll('[data-index]'));
        let currentTimeLabel = '';
        const messages = [];
        const seenMsgIds = new Set();
        if (indexedRows.length > 0) {
          for (const row of indexedRows) {
            const textEls = Array.from(row.querySelectorAll('[data-testid^="message-text-"]'));
            if (textEls.length === 0) {
              const label = String(row.innerText || '').trim();
              if (label && label.length <= 64) {
                currentTimeLabel = label;
              }
              continue;
            }
            for (const textEl of textEls) {
              const id = String(textEl.getAttribute('data-testid') || '').replace(/^message-text-/, '');
              if (!id || seenMsgIds.has(id)) continue;
              seenMsgIds.add(id);
              messages.push({
                id,
                text: String(textEl.innerText || '').trim(),
                timestampLabel: currentTimeLabel
              });
            }
          }
        } else if (list) {
          const textEls = Array.from(list.querySelectorAll('[data-testid^="message-text-"]'));
          for (const textEl of textEls) {
            const id = String(textEl.getAttribute('data-testid') || '').replace(/^message-text-/, '');
            if (!id || seenMsgIds.has(id)) continue;
            seenMsgIds.add(id);
            messages.push({
              id,
              text: String(textEl.innerText || '').trim(),
              timestampLabel: ''
            });
          }
        }
        let currentPath = '';
        try { currentPath = decodeURIComponent(location.pathname || ''); } catch (_) { currentPath = String(location.pathname || ''); }
        const urlMatch = currentPath.match(/\/i\/chat\/([^/?#]+)/);
        const urlCid = urlMatch ? normalizeConversationId(urlMatch[1]) : '';
        const pageMatchesConversation = Boolean(conversationId && urlCid && urlCid === conversationId);
        xchat = {
          containerFound: Boolean(list || panel.querySelector('[data-testid="dm-composer-textarea"]')),
          pageMatchesConversation,
          headerName,
          headerHandle,
          messages
        };
      }
    }

    return {
      url: location.href,
      conversationId,
      xchatPinLocked,
      restStatus,
      rest,
      xchat
    };
    """#

    private static let xDmThreadModuleJS: String = xDmSharedModuleJS + #"""
    export function transform(envelope) {
      if (!envelope || envelope.mode !== 'project_dom') {
        return { ok: false, reason: 'unsupported_mode' };
      }
      const params = envelope.params || {};
      const cid = normalizeConvId(params.conversationId);
      if (!cid) {
        return { ok: false, reason: 'Invalid conversationId format.' };
      }
      const parsedMax = Number(params.maxItems);
      const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) && parsedMax > 0 ? Math.floor(parsedMax) : 25, 100));
      const sourceParam = String(params.source || 'auto').trim().toLowerCase();
      if (!['auto', 'rest', 'xchat'].includes(sourceParam)) {
        return { ok: false, reason: 'source must be auto, rest, or xchat.' };
      }

      const raw = envelope.payload || {};
      const xchatPinLocked = raw.xchatPinLocked === true;
      const isGroup = cid.startsWith('g');

      const ct = raw.rest && raw.rest.conversation_timeline;
      if (sourceParam !== 'xchat' && !isGroup && ct && typeof ct === 'object' && Array.isArray(ct.entries)) {
        const usersById = {};
        if (ct.users && typeof ct.users === 'object') {
          for (const k of Object.keys(ct.users)) {
            const u = mapRestUser(ct.users[k]);
            if (u) usersById[u.id] = u;
          }
        }
        const messages = [];
        for (const entry of ct.entries) {
          const msg = entry && entry.message;
          const md = msg && msg.message_data;
          if (!msg || !md) continue;
          const senderId = String(md.sender_id || '').trim();
          const sender = usersById[senderId];
          messages.push({
            id: String(md.id || msg.id || '').trim(),
            text: String(md.text || ''),
            senderId,
            senderHandle: sender ? sender.handle : '',
            senderName: sender ? sender.name : '',
            timestampMs: parseTsMs(md.time || msg.time),
            edited: Number(md.edit_count || 0) > 0
          });
        }
        messages.sort((a, b) => (a.timestampMs || 0) - (b.timestampMs || 0));
        if (messages.length > 0 || sourceParam === 'rest' || (!raw.xchat && !xchatPinLocked)) {
          const clipped = messages.slice(-maxItems);
          return {
            ok: true,
            inspectedCount: clipped.length,
            output: {
              conversationId: cid,
              status: String(ct.status || 'UNKNOWN'),
              source: 'rest',
              participants: Object.values(usersById),
              messages: clipped
            }
          };
        }
      }

      if (sourceParam !== 'rest') {
        if (xchatPinLocked) {
          return {
            ok: false,
            reason: 'xchat_pin_locked: Unlock your X Chat PIN in a visible Vapor Browser window first.'
          };
        }
        if (raw.xchat && raw.xchat.containerFound === true) {
          if (raw.xchat.pageMatchesConversation !== true) {
            return {
              ok: false,
              reason: 'Active X Chat tab does not match the requested conversationId.'
            };
          }
          const rawMsgs = Array.isArray(raw.xchat.messages) ? raw.xchat.messages : [];
          const clipped = rawMsgs.slice(-maxItems).map((m) => ({
            id: String((m && m.id) || ''),
            text: String((m && m.text) || ''),
            timestampLabel: String((m && m.timestampLabel) || '')
          }));
          return {
            ok: true,
            inspectedCount: clipped.length,
            output: {
              conversationId: cid,
              status: 'XCHAT_DOM',
              source: 'xchat',
              headerName: String(raw.xchat.headerName || ''),
              headerHandle: String(raw.xchat.headerHandle || ''),
              participants: [],
              messages: clipped
            }
          };
        }
      }

      return { ok: false, reason: 'x_dm_thread_unavailable' };
    }
    """#

    // MARK: - X DM Send Preflight, Readback & Transform

    private static let xDmSendPreflightDomJS: String = xDmPageApiHelperJS + #"""
    const convParam = String((params && params.conversationId) || '').trim();
    const handleParam = String((params && params.recipientHandle) || '').trim();
    const idParam = String((params && params.recipientId) || '').trim();
    const providedCount = [convParam, handleParam, idParam].filter(Boolean).length;
    if (providedCount !== 1) {
      return { xchatPinLocked: isXChatPinLocked(), targetKind: 'invalid' };
    }

    // Wait briefly for initial redirect (e.g. /i/chat -> /i/chat/pin/recovery or /messages/compose -> /i/chat/<cid>)
    for (let i = 0; i < 16; i += 1) {
      if (isXChatPinLocked()) break;
      const embed = document.querySelector('[data-testid="xchatEmbedRoute"]');
      const sr = embed && embed.shadowRoot;
      if (sr && (sr.querySelector('[data-testid="dm-composer-textarea"]') || sr.querySelector('[data-testid="dm-inbox-panel"]'))) {
        break;
      }
      await new Promise((r) => setTimeout(r, 250));
    }

    const xchatPinLocked = isXChatPinLocked();
    const embed = document.querySelector('[data-testid="xchatEmbedRoute"]');
    const sr = embed && embed.shadowRoot;
    const composer = sr ? sr.querySelector('[data-testid="dm-composer-textarea"]') : null;
    const xchatMounted = Boolean(sr && (sr.querySelector('[data-testid="dm-inbox-panel"]') || composer));
    const composerFound = Boolean(composer);
    const composerDisabled = Boolean(composer && (composer.disabled || composer.getAttribute('aria-disabled') === 'true'));
    const headerEl = sr ? (sr.querySelector('[data-testid="dm-conversation-username"]') || sr.querySelector('[data-testid="dm-conversation-header"]')) : null;
    const headerName = headerEl ? String(headerEl.innerText || '').split(/\n+/)[0].trim() : '';
    let headerHandle = '';
    if (sr) {
      const panel = sr.querySelector('[data-testid="dm-conversation-panel"]') || sr;
      const link = panel.querySelector('a[href^="https://x.com/"], a[href^="/"]');
      if (link) {
        const href = String(link.getAttribute('href') || '');
        const hm = href.match(/(?:^https?:\/\/(?:www\.)?x\.com)?\/([A-Za-z0-9_]{1,30})(?:\/|$|\?)/);
        if (hm && hm[1] && !['i', 'home', 'messages', 'explore', 'notifications'].includes(hm[1].toLowerCase())) {
          headerHandle = hm[1];
        }
      }
    }

    if (xchatPinLocked) {
      return {
        url: location.href,
        xchatPinLocked: true,
        targetKind: convParam ? 'conversationId' : (handleParam ? 'recipientHandle' : 'recipientId'),
        pageMatchesConversation: false
      };
    }

    const headers = await buildXApiHeaders();

    if (convParam) {
      const cid = normalizeConversationId(convParam);
      let currentPath = '';
      try { currentPath = decodeURIComponent(location.pathname || ''); } catch (_) { currentPath = String(location.pathname || ''); }
      const urlMatch = currentPath.match(/\/i\/chat\/([^/?#]+)/);
      const urlCid = urlMatch ? normalizeConversationId(urlMatch[1]) : '';
      const pageMatchesConversation = Boolean(cid && urlCid && urlCid === cid);
      let readOnly = false;
      let restParticipant = '';
      if (headers && cid && !cid.startsWith('g')) {
        try {
          const r = await fetch(
            '/i/api/1.1/dm/conversation/' + encodeURIComponent(cid) + '.json?include_groups=true&context=FETCH_DM_CONVERSATION',
            { credentials: 'include', headers }
          );
          if (r.ok) {
            const j = await r.json().catch(() => null);
            const ct = j && j.conversation_timeline;
            const conv = ct && ct.conversations && ct.conversations[cid];
            if (conv && conv.read_only === true) readOnly = true;
            const users = ct && ct.users ? Object.values(ct.users) : [];
            const twid = readCookie('twid');
            const myIdMatch = twid.match(/u=(\d+)/);
            const myId = myIdMatch ? myIdMatch[1] : '';
            const other = users.find((u) => u && String(u.id_str || u.id) !== myId);
            if (other && other.screen_name) {
              restParticipant = '@' + other.screen_name + (other.name ? ' (' + other.name + ')' : '');
            }
          }
        } catch (_) {}
      }
      return {
        url: location.href,
        xchatPinLocked: false,
        targetKind: 'conversationId',
        normalizedConversationId: cid,
        pageMatchesConversation,
        readOnly,
        composerFound,
        composerDisabled,
        headerName,
        headerHandle,
        restParticipant
      };
    }

    if (handleParam) {
      const cleanHandle = handleParam.replace(/^https?:\/\/(?:www\.)?(?:x|twitter)\.com\//i, '').replace(/^@+/, '').split(/[/?#]/)[0] || '';
      let canDm = null;
      let resolvedRecipientId = '';
      let recipientName = '';
      let recipientHandle = cleanHandle;
      let lookupStatus = 0;
      if (headers && /^[A-Za-z0-9_]{1,30}$/.test(cleanHandle)) {
        try {
          const r = await fetch(
            '/i/api/1.1/dm/permissions.json?recipient_screen_names=' + encodeURIComponent(cleanHandle) + '&dm_users=true',
            { credentials: 'include', headers }
          );
          lookupStatus = r.status;
          if (r.ok) {
            const j = await r.json().catch(() => null);
            const keys = j && j.permissions && j.permissions.screen_name_keys;
            if (keys && typeof keys === 'object') {
              const k = Object.keys(keys).find((x) => x.toLowerCase() === cleanHandle.toLowerCase());
              if (k && keys[k] && typeof keys[k].can_dm === 'boolean') {
                canDm = keys[k].can_dm;
              }
            }
            const users = j && j.users && typeof j.users === 'object' ? Object.values(j.users) : [];
            const matched = users.find((u) => u && String(u.screen_name || '').toLowerCase() === cleanHandle.toLowerCase());
            if (matched) {
              resolvedRecipientId = String(matched.id_str || matched.id || '').trim();
              recipientHandle = String(matched.screen_name || cleanHandle).trim();
              recipientName = String(matched.name || '').trim();
            }
          }
        } catch (_) {}
      }
      return {
        url: location.href,
        xchatPinLocked: false,
        xchatMounted,
        targetKind: 'recipientHandle',
        lookupStatus,
        canDm,
        resolvedRecipientId,
        recipientHandle,
        recipientName,
        composerFound
      };
    }

    // recipientId path
    const cleanId = idParam.trim();
    let canDm = null;
    let recipientHandle = headerHandle;
    let recipientName = headerName;
    let lookupStatus = 0;
    if (headers && /^[0-9]{1,32}$/.test(cleanId)) {
      try {
        const r = await fetch(
          '/i/api/1.1/dm/permissions.json?recipient_ids=' + encodeURIComponent(cleanId) + '&dm_users=true',
          { credentials: 'include', headers }
        );
        lookupStatus = r.status;
        if (r.ok) {
          const j = await r.json().catch(() => null);
          const keys = j && j.permissions && j.permissions.id_keys;
          if (keys && keys[cleanId] && typeof keys[cleanId].can_dm === 'boolean') {
            canDm = keys[cleanId].can_dm;
          }
          const matched = j && j.users && j.users[cleanId];
          if (matched) {
            recipientHandle = String(matched.screen_name || recipientHandle).trim();
            recipientName = String(matched.name || recipientName).trim();
          }
        }
      } catch (_) {}
    }
    let currentPath = '';
    try { currentPath = decodeURIComponent(location.pathname || ''); } catch (_) { currentPath = String(location.pathname || ''); }
    const twidCookie = readCookie('twid');
    const myIdMatch = twidCookie.match(/u=(\d+)/);
    const viewerUserId = myIdMatch ? myIdMatch[1] : '';
    let urlHasRecipient = false;
    const chatMatch = currentPath.match(/\/i\/chat\/([^/?#]+)/);
    if (chatMatch && chatMatch[1]) {
      const pair = chatMatch[1].replace(/:/g, '-');
      if (/^[0-9]{1,32}-[0-9]{1,32}$/.test(pair)) {
        const [a, b] = pair.split('-');
        if (viewerUserId) {
          urlHasRecipient = (cleanId === viewerUserId)
            ? (a === viewerUserId && b === viewerUserId)
            : ((a === viewerUserId && b === cleanId) || (b === viewerUserId && a === cleanId));
        } else {
          urlHasRecipient = (a === cleanId || b === cleanId);
        }
      }
    } else if (/^\/messages\/compose\/?$/.test(currentPath)) {
      try {
        urlHasRecipient = new URLSearchParams(location.search || '').get('recipient_id') === cleanId;
      } catch (_) {}
    }
    return {
      url: location.href,
      urlPathname: currentPath,
      urlSearch: String(location.search || ''),
      viewerUserId,
      xchatPinLocked: false,
      xchatMounted,
      targetKind: 'recipientId',
      lookupStatus,
      canDm,
      resolvedRecipientId: cleanId,
      recipientHandle,
      recipientName,
      urlHasRecipient,
      composerFound,
      composerDisabled
    };
    """#

    private static let xDmSendReadbackDomJS: String = xDmPageApiHelperJS + #"""
    const sentText = String((params && params.text) || '').trim();
    const snippet = sentText.slice(0, 64).toLowerCase();
    const embed = document.querySelector('[data-testid="xchatEmbedRoute"]');
    const sr = embed && embed.shadowRoot;
    const overlays = document.querySelector('[data-testid="xchatEmbedOverlays"]');
    const ovSr = overlays && overlays.shadowRoot;

    let currentPath = '';
    try { currentPath = decodeURIComponent(location.pathname || ''); } catch (_) { currentPath = String(location.pathname || ''); }
    const urlMatch = currentPath.match(/\/i\/chat\/([^/?#]+)/);
    const conversationId = urlMatch ? normalizeConversationId(urlMatch[1]) : '';

    let composerPresent = false;
    let composerCleared = false;
    let messageFound = false;
    let lastMessageId = '';
    let errorAlert = '';

    for (let attempt = 0; attempt < 8; attempt += 1) {
      messageFound = false;
      lastMessageId = '';
      errorAlert = '';
      const ta = sr ? sr.querySelector('[data-testid="dm-composer-textarea"]') : null;
      composerPresent = Boolean(ta);
      composerCleared = Boolean(ta && String(ta.value || '').trim().length === 0);

      const textEls = sr ? Array.from(sr.querySelectorAll('[data-testid^="message-text-"]')) : [];
      const tail = textEls.slice(-8);
      for (let i = tail.length - 1; i >= 0; i -= 1) {
        const el = tail[i];
        const t = String(el.innerText || '').trim().toLowerCase();
        if (snippet && t.includes(snippet)) {
          messageFound = true;
          lastMessageId = String(el.getAttribute('data-testid') || '').replace(/^message-text-/, '');
          break;
        }
      }

      const roots = [sr, ovSr, document].filter(Boolean);
      for (const root of roots) {
        const alerts = Array.from(root.querySelectorAll('[role="alert"], [data-testid="toast"]')).filter(isVisibleEl);
        for (const a of alerts) {
          const msg = String(a.innerText || '').trim();
          if (msg && /(error|fail|could not|cannot|unable|blocked|limit|couldn't)/i.test(msg)) {
            errorAlert = msg.slice(0, 200);
            break;
          }
        }
        if (errorAlert) break;
      }

      if (errorAlert || (messageFound && (!composerPresent || composerCleared))) break;
      await new Promise((r) => setTimeout(r, 250));
    }

    return {
      url: location.href,
      conversationId,
      messageFound,
      lastMessageId,
      composerPresent,
      composerCleared,
      errorAlert
    };
    """#

    private static let xDmSendModuleJS: String = xDmSharedModuleJS + #"""
    export function transform(envelope) {
      if (!envelope) {
        return { ok: false, reason: 'missing_envelope' };
      }
      const params = envelope.params || {};
      const text = String(params.text || '').trim();

      if (envelope.mode === 'verify_preflight') {
        if (!text) {
          return { ok: false, reason: 'Direct message text must not be empty.' };
        }
        if (text.length > 10000) {
          return { ok: false, reason: 'Direct message text exceeds the 10,000-character limit.' };
        }
        const convRaw = String(params.conversationId || '').trim();
        const handleRaw = String(params.recipientHandle || '').trim();
        const idRaw = String(params.recipientId || '').trim();
        const targets = [convRaw, handleRaw, idRaw].filter(Boolean);
        if (targets.length !== 1) {
          return { ok: false, reason: 'Provide exactly one of conversationId, recipientHandle, or recipientId.' };
        }

        const dom = (envelope.payload && envelope.payload.dom) || {};
        if (dom.xchatPinLocked === true) {
          return {
            ok: false,
            reason: 'X Chat is locked behind a PIN. Open https://x.com/i/chat in Vapor Browser, run show to unlock your PIN, then retry.'
          };
        }

        if (convRaw) {
          if (convRaw.includes(':')) {
            return { ok: false, reason: 'Use dash-separated conversationId format (for example 100000001-200000002) instead of colons.' };
          }
          const cid = normalizeConvId(convRaw);
          if (!cid) {
            return { ok: false, reason: 'Invalid conversationId format.' };
          }
          if (dom.pageMatchesConversation !== true) {
            return { ok: false, reason: 'Active X Chat tab does not match the requested conversationId.' };
          }
          if (dom.readOnly === true) {
            return { ok: false, reason: 'Target X direct message conversation is read-only.' };
          }
          if (dom.composerFound !== true || dom.composerDisabled === true) {
            return { ok: false, reason: 'X Chat message composer is not ready or is disabled in this conversation.' };
          }
          const display = String(dom.restParticipant || '').trim()
            || (dom.headerHandle ? '@' + dom.headerHandle + (dom.headerName ? ' (' + dom.headerName + ')' : '') : '')
            || String(dom.headerName || cid).trim();
          return {
            ok: true,
            resolved: {
              needsComposeNavigate: 'false',
              conversationId: cid
            },
            summaryDetail: 'DM to ' + display
          };
        }

        if (handleRaw) {
          const cleanHandle = normalizeHandle(handleRaw);
          if (!cleanHandle) {
            return { ok: false, reason: 'Invalid recipientHandle format.' };
          }
          if (dom.xchatMounted !== true) {
            return {
              ok: false,
              reason: 'X Chat is not mounted on this tab. Open https://x.com/i/chat or omit --tab so Vapor Browser can verify X Chat PIN status.'
            };
          }
          const resolvedId = String(dom.resolvedRecipientId || '').trim();
          if (!/^[0-9]{1,32}$/.test(resolvedId)) {
            return { ok: false, reason: 'Could not resolve X user @' + cleanHandle + ' via DM permissions.' };
          }
          if (dom.canDm !== true) {
            return { ok: false, reason: 'Recipient @' + (dom.recipientHandle || cleanHandle) + ' does not accept direct messages from this viewer.' };
          }
          const finalHandle = String(dom.recipientHandle || cleanHandle).trim();
          const finalName = String(dom.recipientName || '').trim();
          return {
            ok: true,
            resolved: {
              resolvedRecipientId: resolvedId,
              needsComposeNavigate: 'true',
              recipientHandle: finalHandle
            },
            summaryDetail: 'DM to @' + finalHandle + (finalName ? ' (' + finalName + ')' : '')
          };
        }

        // recipientId path
        if (!/^[0-9]{1,32}$/.test(idRaw)) {
          return { ok: false, reason: 'recipientId must be a numeric X user ID.' };
        }
        let recipientUrlMatches = dom.urlHasRecipient === true;
        if (typeof dom.urlPathname === 'string') {
          let decodedPath = dom.urlPathname;
          try { decodedPath = decodeURIComponent(decodedPath); } catch (_) {}
          const myId = String(dom.viewerUserId || '').trim();
          recipientUrlMatches = false;
          const chatMatch = decodedPath.match(/\/i\/chat\/([^/?#]+)/);
          if (chatMatch && chatMatch[1]) {
            const pair = chatMatch[1].replace(/:/g, '-');
            if (/^[0-9]{1,32}-[0-9]{1,32}$/.test(pair)) {
              const parts = pair.split('-');
              const a = parts[0];
              const b = parts[1];
              if (myId) {
                recipientUrlMatches = (idRaw === myId)
                  ? (a === myId && b === myId)
                  : ((a === myId && b === idRaw) || (b === myId && a === idRaw));
              } else {
                recipientUrlMatches = (a === idRaw || b === idRaw);
              }
            }
          } else if (/^\/messages\/compose\/?$/.test(decodedPath)) {
            const q = String(dom.urlSearch || '').replace(/^\?/, '');
            for (const kv of q.split('&')) {
              const idx = kv.indexOf('=');
              const k = idx >= 0 ? kv.slice(0, idx) : kv;
              const v = idx >= 0 ? kv.slice(idx + 1) : '';
              let dk = k;
              let dv = v;
              try { dk = decodeURIComponent(k.replace(/\+/g, ' ')); } catch (_) {}
              try { dv = decodeURIComponent(v.replace(/\+/g, ' ')); } catch (_) {}
              if (dk === 'recipient_id' && dv === idRaw) {
                recipientUrlMatches = true;
                break;
              }
            }
          }
        }
        if (!recipientUrlMatches) {
          return { ok: false, reason: 'Active X Chat tab does not match the requested recipientId.' };
        }
        if (dom.canDm !== true) {
          return { ok: false, reason: 'Recipient ' + idRaw + ' does not accept direct messages from this viewer.' };
        }
        if (dom.composerFound !== true || dom.composerDisabled === true) {
          return { ok: false, reason: 'X Chat message composer is not ready for recipient ' + idRaw + '.' };
        }
        const finalHandle = String(dom.recipientHandle || '').trim();
        const finalName = String(dom.recipientName || '').trim();
        const display = finalHandle
          ? '@' + finalHandle + (finalName ? ' (' + finalName + ')' : '')
          : (finalName || idRaw);
        return {
          ok: true,
          resolved: {
            needsComposeNavigate: 'false',
            resolvedRecipientId: idRaw
          },
          summaryDetail: 'DM to ' + display
        };
      }

      if (envelope.mode === 'verify_readback') {
        const dom = (envelope.payload && (envelope.payload.domReadback || envelope.payload.dom)) || envelope.payload || {};
        const errorAlert = String(dom.errorAlert || '').trim();
        const messageFound = dom.messageFound === true;
        const composerPresent = dom.composerPresent === true;
        const composerCleared = composerPresent && dom.composerCleared === true;
        const confirmedMessage = messageFound && (!composerPresent || composerCleared);
        const positive = confirmedMessage || composerCleared;

        if (errorAlert) {
          if (positive) {
            return {
              status: 'unknown',
              output: null,
              reason: 'X Chat reported an error while positive send signals were also observed: ' + errorAlert
            };
          }
          return {
            status: 'absent',
            output: null,
            reason: 'X Chat rejected the direct message: ' + errorAlert
          };
        }
        if (confirmedMessage) {
          return {
            status: 'applied',
            output: {
              sent: true,
              conversationId: String(dom.conversationId || params.conversationId || ''),
              messageId: String(dom.lastMessageId || ''),
              url: String(dom.url || '')
            }
          };
        }
        if (messageFound && composerPresent && !composerCleared) {
          return {
            status: 'unknown',
            output: null,
            reason: 'Matching message text was seen in the thread, but the composer did not clear after sending.'
          };
        }
        return {
          status: 'unknown',
          output: null,
          reason: composerCleared
            ? 'Composer cleared after sending, but the new message bubble was not yet visible in readback.'
            : 'Could not verify whether the X direct message was delivered.'
        };
      }

      return { ok: false, reason: 'unsupported_mode' };
    }
    """#
}
