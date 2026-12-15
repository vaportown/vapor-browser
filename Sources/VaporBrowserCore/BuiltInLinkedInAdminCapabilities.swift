// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

import Foundation

extension BuiltInCapabilities {
    // MARK: - 27. linkedin.dm.inbox.read@1

    public static let linkedInDmInboxReadV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("linkedin.dm.inbox.read@1"),
            summary: "Read LinkedIn direct message conversations from the personal messaging inbox or an administered company page inbox.",
            allowedOrigins: [linkedInOrigin],
            entryPathTemplate: "/messaging/",
            entryPathRules: [
                CapabilityEntryPathRule(
                    whenParamPresent: "companyId",
                    pathTemplate: "/company/{{companyId}}/admin/inbox/"
                )
            ],
            safety: .read,
            subjectProbe: linkedInSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "maxItems",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of message conversations to return (1-50).",
                    defaultValue: .int(20)
                ),
                CapabilityParamSpec(
                    name: "unreadOnly",
                    type: .boolean,
                    required: false,
                    summary: "Return only unread conversations when true.",
                    defaultValue: .bool(false)
                ),
                CapabilityParamSpec(
                    name: "companyId",
                    type: .string,
                    required: false,
                    summary: "Optional numeric LinkedIn company ID from linkedin.company.list@1 to read that company page's inbox."
                ),
            ],
            rung1: Rung1Spec(
                tapUrlSubstrings: ["messengerConversations", "/voyagerMessagingGraphQL/graphql"],
                warmFetchEnabled: false,
                tapWaitMs: 6_000,
                tapPreSteps: [
                    CapabilityUIStep(
                        kind: .waitFor,
                        locator: SemanticLocator(
                            cssSelector: "main .msg-conversations-container__conversations-list, main .msg-conversation-listitem, .org-inbox-scaffold__list, .org-inbox-thread__container"
                        ),
                        settleMs: 1_000,
                        timeoutMs: 10_000
                    ),
                    CapabilityUIStep(
                        kind: .waitFor,
                        locator: SemanticLocator(cssSelector: ".org-inbox-scaffold__list, .org-inbox-thread__container"),
                        settleMs: 100,
                        timeoutMs: 8_000,
                        whenParam: "companyId"
                    ),
                    CapabilityUIStep(
                        kind: .waitFor,
                        locator: SemanticLocator(cssSelector: "a[href*='/company/{{companyId}}/admin/inbox']"),
                        settleMs: 100,
                        timeoutMs: 8_000,
                        whenParam: "companyId"
                    ),
                ]
            ),
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: ".msg-conversations-container__conversations-list, .msg-conversation-listitem, .org-inbox-scaffold__list, .org-inbox-thread__container, .msg-s-message-list, .msg-form__contenteditable, textarea.org-inbox-thread-footer__contenteditable, body"
                    ),
                    settleMs: 1_200,
                    timeoutMs: 10_000
                )
            ],
            rung2DomExtractorJS: linkedInDmInboxDomExtractorJS
        ),
        moduleSource: linkedInDmInboxModuleJS,
        fixtures: [
            CapabilityFixture(
                name: "personal_inbox_network_tap_ok",
                mode: "project_network",
                params: ["maxItems": .int(10), "unreadOnly": .bool(false)],
                rawPayload: .array([
                    .object([
                        "url": .string("https://www.linkedin.com/voyager/api/voyagerMessagingGraphQL/graphql?queryId=messengerConversations.abc123&variables=(mailboxUrn:urn%3Ali%3Afsd_profile%3AACoAA0000000001)"),
                        "status": .int(200),
                        "body": .object([
                            "data": .object([
                                "messengerConversationsBySyncToken": .object([
                                    "elements": .array([
                                        .object([
                                            "entityUrn": .string("urn:li:msg_conversation:(urn:li:fsd_profile:ACoAA0000000001,2-MTcwMDAwMDAwMDAwMA==)"),
                                            "backendUrn": .string("urn:li:messagingThread:2-MTcwMDAwMDAwMDAwMA=="),
                                            "unreadCount": .int(2),
                                            "read": .bool(false),
                                            "groupChat": .bool(false),
                                            "lastActivityAt": .int(1_700_000_100_000),
                                            "conversationParticipants": .array([
                                                .object([
                                                    "hostIdentityUrn": .string("urn:li:fsd_profile:ACoAA0000000002"),
                                                    "participantType": .object([
                                                        "member": .object([
                                                            "firstName": .object(["text": .string("Grace")]),
                                                            "lastName": .object(["text": .string("Hopper")]),
                                                            "profileUrl": .string("https://www.linkedin.com/in/grace-hopper/"),
                                                            "headline": .object(["text": .string("Compiler Architect")]),
                                                            "distance": .string("DISTANCE_1"),
                                                        ])
                                                    ]),
                                                ])
                                            ]),
                                            "messages": .object([
                                                "elements": .array([
                                                    .object([
                                                        "deliveredAt": .int(1_700_000_100_000),
                                                        "body": .object(["text": .string("Let us review the compiler release.")]),
                                                        "sender": .object([
                                                            "participantType": .object([
                                                                "member": .object([
                                                                    "firstName": .object(["text": .string("Grace")]),
                                                                    "lastName": .object(["text": .string("Hopper")]),
                                                                ])
                                                            ])
                                                        ]),
                                                    ])
                                                ])
                                            ]),
                                        ])
                                    ])
                                ])
                            ])
                        ]),
                    ])
                ]),
                expectedInspectedCount: 1,
                expectedOutput: .object([
                    "mailbox": .string("personal"),
                    "items": .array([
                        .object([
                            "threadId": .string("2-MTcwMDAwMDAwMDAwMA=="),
                            "threadUrn": .string("urn:li:messagingThread:2-MTcwMDAwMDAwMDAwMA=="),
                            "title": .string("Grace Hopper"),
                            "participants": .array([
                                .object([
                                    "name": .string("Grace Hopper"),
                                    "handle": .string("grace-hopper"),
                                    "profileUrl": .string("https://www.linkedin.com/in/grace-hopper/"),
                                    "headline": .string("Compiler Architect"),
                                    "distance": .string("1st"),
                                    "isCompany": .bool(false),
                                ])
                            ]),
                            "unread": .bool(true),
                            "unreadCount": .int(2),
                            "groupChat": .bool(false),
                            "lastActivityMs": .int(1_700_000_100_000),
                            "lastMessage": .object([
                                "text": .string("Let us review the compiler release."),
                                "deliveredAtMs": .int(1_700_000_100_000),
                                "senderName": .string("Grace Hopper"),
                            ]),
                            "url": .string("https://www.linkedin.com/messaging/thread/2-MTcwMDAwMDAwMDAwMA%3D%3D/"),
                            "mailbox": .string("personal"),
                        ])
                    ]),
                ])
            ),
            CapabilityFixture(
                name: "company_inbox_network_tap_ok",
                mode: "project_network",
                params: ["companyId": .string("1000001"), "maxItems": .int(10), "unreadOnly": .bool(false)],
                rawPayload: .array([
                    .object([
                        "url": .string("https://www.linkedin.com/voyager/api/voyagerMessagingGraphQL/graphql?queryId=messengerConversations.abc123&variables=(mailboxUrn:urn%3Ali%3Afsd_pageMailbox%3A9000001)"),
                        "status": .int(200),
                        "body": .object([
                            "data": .object([
                                "messengerConversationsByCategoryQuery": .object([
                                    "elements": .array([
                                        .object([
                                            "backendUrn": .string("urn:li:messagingThread:2-MTcwMDAwMDAwMDAwMQ=="),
                                            "unreadCount": .int(0),
                                            "read": .bool(true),
                                            "groupChat": .bool(false),
                                            "lastActivityAt": .int(1_700_000_200_000),
                                            "conversationParticipants": .array([
                                                .object([
                                                    "participantType": .object([
                                                        "member": .object([
                                                            "firstName": .object(["text": .string("Alan")]),
                                                            "lastName": .object(["text": .string("Turing")]),
                                                            "profileUrl": .string("https://www.linkedin.com/in/alan-turing/"),
                                                        ])
                                                    ])
                                                ])
                                            ]),
                                            "messages": .object([
                                                "elements": .array([
                                                    .object([
                                                        "deliveredAt": .int(1_700_000_200_000),
                                                        "body": .object(["text": .string("Question about your company page.")]),
                                                    ])
                                                ])
                                            ]),
                                        ])
                                    ])
                                ])
                            ])
                        ]),
                    ])
                ]),
                expectedInspectedCount: 1,
                expectedOutput: .object([
                    "mailbox": .string("company:1000001"),
                    "items": .array([
                        .object([
                            "threadId": .string("2-MTcwMDAwMDAwMDAwMQ=="),
                            "threadUrn": .string("urn:li:messagingThread:2-MTcwMDAwMDAwMDAwMQ=="),
                            "title": .string("Alan Turing"),
                            "participants": .array([
                                .object([
                                    "name": .string("Alan Turing"),
                                    "handle": .string("alan-turing"),
                                    "profileUrl": .string("https://www.linkedin.com/in/alan-turing/"),
                                    "headline": .string(""),
                                    "distance": .string(""),
                                    "isCompany": .bool(false),
                                ])
                            ]),
                            "unread": .bool(false),
                            "unreadCount": .int(0),
                            "groupChat": .bool(false),
                            "lastActivityMs": .int(1_700_000_200_000),
                            "lastMessage": .object([
                                "text": .string("Question about your company page."),
                                "deliveredAtMs": .int(1_700_000_200_000),
                                "senderName": .string(""),
                            ]),
                            "url": .string("https://www.linkedin.com/company/1000001/admin/inbox/thread/2-MTcwMDAwMDAwMDAwMQ%3D%3D/"),
                            "mailbox": .string("company:1000001"),
                        ])
                    ]),
                ])
            ),
            CapabilityFixture(
                name: "schema_drift_fails_closed_even_when_unread_only",
                mode: "project_network",
                params: ["unreadOnly": .bool(true)],
                rawPayload: .array([
                    .object([
                        "url": .string("https://www.linkedin.com/voyager/api/voyagerMessagingGraphQL/graphql?queryId=messengerConversations.abc123&variables=(mailboxUrn:urn%3Ali%3Afsd_profile%3AACoAA0000000001)"),
                        "status": .int(200),
                        "body": .object(["data": .object(["unexpectedField": .array([])])]),
                    ])
                ]),
                expectedOutput: .object([
                    "ok": .bool(false),
                    "reason": .string("linkedin_dm_inbox_schema_drift"),
                ])
            ),
            CapabilityFixture(
                name: "dom_fallback_fails_closed_on_mailbox_mismatch",
                mode: "project_dom",
                params: ["companyId": .string("1000001")],
                rawPayload: .object([
                    "pageMatchesMailbox": .bool(false),
                    "containerFound": .bool(true),
                    "items": .array([]),
                ]),
                expectedOutput: .object([
                    "ok": .bool(false),
                    "reason": .string("Active LinkedIn tab does not match the requested messaging mailbox."),
                ])
            ),
        ]
    )

    // MARK: - 28. linkedin.dm.thread.read@1

    public static let linkedInDmThreadReadV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("linkedin.dm.thread.read@1"),
            summary: "Read messages from a LinkedIn direct message thread in either the personal inbox or an administered company page inbox.",
            allowedOrigins: [linkedInOrigin],
            entryPathTemplate: "/messaging/thread/{{threadId}}/",
            entryPathRules: [
                CapabilityEntryPathRule(
                    whenParamPresent: "companyId",
                    pathTemplate: "/company/{{companyId}}/admin/inbox/thread/{{threadId}}/"
                )
            ],
            safety: .read,
            subjectProbe: linkedInSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "threadId",
                    type: .string,
                    required: true,
                    summary: "Thread identifier from linkedin.dm.inbox.read@1 (for example 2-MTcwMDAwMDAwMDAwMA==)."
                ),
                CapabilityParamSpec(
                    name: "maxItems",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of messages to return (1-100).",
                    defaultValue: .int(25)
                ),
                CapabilityParamSpec(
                    name: "companyId",
                    type: .string,
                    required: false,
                    summary: "Optional numeric LinkedIn company ID when reading a thread in a company page inbox."
                ),
            ],
            rung1: Rung1Spec(
                tapUrlSubstrings: ["messengerMessages", "/voyagerMessagingGraphQL/graphql"],
                warmFetchEnabled: false,
                tapWaitMs: 6_000,
                tapPreSteps: [
                    CapabilityUIStep(
                        kind: .waitFor,
                        locator: SemanticLocator(
                            cssSelector: "main .msg-s-message-list, main .msg-s-message-list-content, main .msg-form__contenteditable, .org-inbox-thread__container"
                        ),
                        settleMs: 1_000,
                        timeoutMs: 10_000
                    ),
                    CapabilityUIStep(
                        kind: .waitFor,
                        locator: SemanticLocator(cssSelector: ".org-inbox-thread__container"),
                        settleMs: 100,
                        timeoutMs: 8_000,
                        whenParam: "companyId"
                    ),
                    CapabilityUIStep(
                        kind: .waitFor,
                        locator: SemanticLocator(cssSelector: "a[href*='/company/{{companyId}}/admin/inbox']"),
                        settleMs: 100,
                        timeoutMs: 8_000,
                        whenParam: "companyId"
                    ),
                ]
            ),
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: ".msg-s-message-list, .msg-s-message-list-content, .org-inbox-thread__container, .msg-form__contenteditable, textarea.org-inbox-thread-footer__contenteditable, body"
                    ),
                    settleMs: 1_200,
                    timeoutMs: 10_000
                )
            ],
            rung2DomExtractorJS: linkedInDmThreadDomExtractorJS
        ),
        moduleSource: linkedInDmThreadModuleJS,
        fixtures: [
            CapabilityFixture(
                name: "thread_network_tap_ok",
                mode: "project_network",
                params: ["threadId": .string("2-MTcwMDAwMDAwMDAwMA=="), "maxItems": .int(10)],
                rawPayload: .array([
                    .object([
                        "url": .string("https://www.linkedin.com/voyager/api/voyagerMessagingGraphQL/graphql?queryId=messengerMessages.abc123&variables=(conversationUrn:urn%3Ali%3Amsg_conversation%3A(urn%3Ali%3Afsd_profile%3AACoAA0000000001%2C2-MTcwMDAwMDAwMDAwMA%3D%3D))"),
                        "status": .int(200),
                        "body": .object([
                            "data": .object([
                                "messengerMessagesBySyncToken": .object([
                                    "elements": .array([
                                        .object([
                                            "entityUrn": .string("urn:li:msg_message:(urn:li:fsd_profile:ACoAA0000000001,2-msg-2)"),
                                            "deliveredAt": .int(1_700_000_200_000),
                                            "body": .object(["text": .string("Sounds good, pushing now.")]),
                                            "sender": .object([
                                                "hostIdentityUrn": .string("urn:li:fsd_profile:ACoAA0000000001"),
                                                "participantType": .object([
                                                    "member": .object([
                                                        "firstName": .object(["text": .string("Ada")]),
                                                        "lastName": .object(["text": .string("Lovelace")]),
                                                        "profileUrl": .string("https://www.linkedin.com/in/ada-lovelace/"),
                                                    ])
                                                ]),
                                            ]),
                                        ]),
                                        .object([
                                            "entityUrn": .string("urn:li:msg_message:(urn:li:fsd_profile:ACoAA0000000002,2-msg-1)"),
                                            "deliveredAt": .int(1_700_000_100_000),
                                            "body": .object(["text": .string("Ready for review?")]),
                                            "sender": .object([
                                                "hostIdentityUrn": .string("urn:li:fsd_profile:ACoAA0000000002"),
                                                "participantType": .object([
                                                    "member": .object([
                                                        "firstName": .object(["text": .string("Grace")]),
                                                        "lastName": .object(["text": .string("Hopper")]),
                                                        "profileUrl": .string("https://www.linkedin.com/in/grace-hopper/"),
                                                    ])
                                                ]),
                                            ]),
                                        ]),
                                    ])
                                ])
                            ])
                        ]),
                    ])
                ]),
                expectedInspectedCount: 2,
                expectedOutput: .object([
                    "threadId": .string("2-MTcwMDAwMDAwMDAwMA=="),
                    "mailbox": .string("personal"),
                    "source": .string("graphql"),
                    "messages": .array([
                        .object([
                            "messageId": .string("urn:li:msg_message:(urn:li:fsd_profile:ACoAA0000000002,2-msg-1)"),
                            "text": .string("Ready for review?"),
                            "subject": .string(""),
                            "deliveredAtMs": .int(1_700_000_100_000),
                            "senderName": .string("Grace Hopper"),
                            "senderHandle": .string("grace-hopper"),
                            "senderProfileUrl": .string("https://www.linkedin.com/in/grace-hopper/"),
                            "senderUrn": .string("urn:li:fsd_profile:ACoAA0000000002"),
                        ]),
                        .object([
                            "messageId": .string("urn:li:msg_message:(urn:li:fsd_profile:ACoAA0000000001,2-msg-2)"),
                            "text": .string("Sounds good, pushing now."),
                            "subject": .string(""),
                            "deliveredAtMs": .int(1_700_000_200_000),
                            "senderName": .string("Ada Lovelace"),
                            "senderHandle": .string("ada-lovelace"),
                            "senderProfileUrl": .string("https://www.linkedin.com/in/ada-lovelace/"),
                            "senderUrn": .string("urn:li:fsd_profile:ACoAA0000000001"),
                        ]),
                    ]),
                ])
            ),
            CapabilityFixture(
                name: "thread_dom_fallback_fails_closed_on_page_mismatch",
                mode: "project_dom",
                params: ["threadId": .string("2-MTcwMDAwMDAwMDAwMA==")],
                rawPayload: .object([
                    "pageMatchesThread": .bool(false),
                    "containerFound": .bool(true),
                    "messages": .array([]),
                ]),
                expectedOutput: .object([
                    "ok": .bool(false),
                    "reason": .string("Active LinkedIn tab does not match the requested threadId."),
                ])
            ),
        ]
    )

    // MARK: - 29. linkedin.dm.send@1

    public static let linkedInDmSendV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("linkedin.dm.send@1"),
            summary: "Send a LinkedIn direct message in an existing personal or company page thread after preflight thread verification and human confirmation.",
            allowedOrigins: [linkedInOrigin],
            entryPathTemplate: "/messaging/thread/{{threadId}}/",
            entryPathRules: [
                CapabilityEntryPathRule(
                    whenParamPresent: "companyId",
                    pathTemplate: "/company/{{companyId}}/admin/inbox/thread/{{threadId}}/"
                )
            ],
            safety: .writeConfirmed,
            subjectProbe: linkedInSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "threadId",
                    type: .string,
                    required: true,
                    summary: "Target thread identifier from linkedin.dm.inbox.read@1 (for example 2-MTcwMDAwMDAwMDAwMA==)."
                ),
                CapabilityParamSpec(
                    name: "text",
                    type: .string,
                    required: true,
                    summary: "Direct message text to send (1-8000 characters)."
                ),
                CapabilityParamSpec(
                    name: "companyId",
                    type: .string,
                    required: false,
                    summary: "Optional numeric LinkedIn company ID when replying from an administered company page inbox."
                ),
            ],
            rung1: nil,
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: ".msg-form__contenteditable[role='textbox']",
                        scopeSelector: "main"
                    ),
                    settleMs: 300,
                    timeoutMs: 12_000,
                    whenParam: "mailboxScope",
                    whenEquals: "personal"
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: "textarea.org-inbox-thread-footer__contenteditable",
                        scopeSelector: ".org-inbox-thread__container"
                    ),
                    settleMs: 300,
                    timeoutMs: 12_000,
                    whenParam: "mailboxScope",
                    whenEquals: "company"
                ),
                CapabilityUIStep(
                    kind: .attachFiles,
                    locator: SemanticLocator(
                        cssSelector: "input.msg-form__attachment-upload-input[type='file']",
                        scopeSelector: "main"
                    ),
                    value: "main .msg-form__attachment-preview, main .msg-form__attachments-container img, main .msg-form__attachment-thumbnail, main button.msg-form__send-button:not([disabled])",
                    settleMs: 600,
                    timeoutMs: 25_000,
                    whenParam: "mailboxScope",
                    whenEquals: "personal",
                    onlyWhenAttachmentsPresent: true
                ),
                CapabilityUIStep(
                    kind: .attachFiles,
                    locator: SemanticLocator(
                        cssSelector: "input.msg-form__attachment-upload-input[type='file']",
                        scopeSelector: ".org-inbox-thread__container"
                    ),
                    value: ".org-inbox-thread__container .msg-form__attachment-preview, .org-inbox-thread__container .msg-form__attachments-container img, .org-inbox-thread__container .msg-form__attachment-thumbnail, .org-inbox-thread__container button.artdeco-button--primary:not([disabled])",
                    settleMs: 600,
                    timeoutMs: 25_000,
                    whenParam: "mailboxScope",
                    whenEquals: "company",
                    onlyWhenAttachmentsPresent: true
                ),
                CapabilityUIStep(
                    kind: .fill,
                    locator: SemanticLocator(
                        cssSelector: ".msg-form__contenteditable[role='textbox']",
                        scopeSelector: "main"
                    ),
                    paramName: "text",
                    settleMs: 350,
                    whenParam: "mailboxScope",
                    whenEquals: "personal"
                ),
                CapabilityUIStep(
                    kind: .fill,
                    locator: SemanticLocator(
                        cssSelector: "textarea.org-inbox-thread-footer__contenteditable",
                        scopeSelector: ".org-inbox-thread__container"
                    ),
                    paramName: "text",
                    settleMs: 350,
                    whenParam: "mailboxScope",
                    whenEquals: "company"
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        cssSelector: "button.msg-form__send-button",
                        scopeSelector: "main"
                    ),
                    settleMs: 1_600,
                    whenParam: "sendMode",
                    whenEquals: "personal_button"
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        role: "button",
                        name: "Send",
                        scopeSelector: ".org-inbox-thread__container"
                    ),
                    settleMs: 1_600,
                    whenParam: "sendMode",
                    whenEquals: "company_button"
                ),
                CapabilityUIStep(
                    kind: .press,
                    locator: SemanticLocator(
                        cssSelector: ".msg-form__contenteditable[role='textbox']",
                        scopeSelector: "main"
                    ),
                    value: "Enter",
                    settleMs: 1_600,
                    whenParam: "sendMode",
                    whenEquals: "personal_enter"
                ),
                CapabilityUIStep(
                    kind: .press,
                    locator: SemanticLocator(
                        cssSelector: "textarea.org-inbox-thread-footer__contenteditable",
                        scopeSelector: ".org-inbox-thread__container"
                    ),
                    value: "Enter",
                    settleMs: 1_600,
                    whenParam: "sendMode",
                    whenEquals: "company_enter"
                ),
            ],
            writePreflightDomJS: linkedInDmSendPreflightDomJS,
            writeReadbackDomJS: linkedInDmSendReadbackDomJS,
            allowsAttachments: true
        ),
        moduleSource: linkedInDmSendModuleJS,
        fixtures: [
            CapabilityFixture(
                name: "preflight_ok_personal_thread",
                mode: "verify_preflight",
                params: ["threadId": .string("2-MTcwMDAwMDAwMDAwMA=="), "text": .string("Hello Grace")],
                rawPayload: .object([
                    "attachmentCount": .int(0),
                    "dom": .object([
                        "urlPathname": .string("/messaging/thread/2-MTcwMDAwMDAwMDAwMA==/"),
                        "pageMatchesThread": .bool(true),
                        "composerFound": .bool(true),
                        "composerDisabled": .bool(false),
                        "hasSendButton": .bool(true),
                        "fileInputFound": .bool(true),
                        "recipientName": .string("Grace Hopper"),
                        "companyName": .string(""),
                    ]),
                ]),
                expectedOutput: .object([
                    "ok": .bool(true),
                    "resolved": .object([
                        "threadId": .string("2-MTcwMDAwMDAwMDAwMA=="),
                        "mailbox": .string("personal"),
                        "mailboxScope": .string("personal"),
                        "sendMode": .string("personal_button"),
                    ]),
                    "summaryDetail": .string("LinkedIn DM to Grace Hopper"),
                ])
            ),
            CapabilityFixture(
                name: "preflight_blocks_thread_mismatch",
                mode: "verify_preflight",
                params: ["threadId": .string("2-MTcwMDAwMDAwMDAwMA=="), "text": .string("Hello")],
                rawPayload: .object([
                    "attachmentCount": .int(0),
                    "dom": .object([
                        "urlPathname": .string("/messaging/thread/2-DIFFERENT==/"),
                        "pageMatchesThread": .bool(false),
                        "composerFound": .bool(true),
                        "composerDisabled": .bool(false),
                    ]),
                ]),
                expectedOutput: .object([
                    "ok": .bool(false),
                    "reason": .string("Active LinkedIn tab does not match the requested threadId and mailbox."),
                ])
            ),
            CapabilityFixture(
                name: "readback_applied_when_message_visible_and_composer_cleared",
                mode: "verify_readback",
                params: ["threadId": .string("2-MTcwMDAwMDAwMDAwMA=="), "text": .string("Hello Grace")],
                rawPayload: .object([
                    "domReadback": .object([
                        "url": .string("https://www.linkedin.com/messaging/thread/2-MTcwMDAwMDAwMDAwMA==/"),
                        "messageFound": .bool(true),
                        "composerPresent": .bool(true),
                        "composerCleared": .bool(true),
                        "errorAlert": .string(""),
                    ])
                ]),
                expectedOutput: .object([
                    "status": .string("applied"),
                    "output": .object([
                        "sent": .bool(true),
                        "threadId": .string("2-MTcwMDAwMDAwMDAwMA=="),
                        "mailbox": .string("personal"),
                        "url": .string("https://www.linkedin.com/messaging/thread/2-MTcwMDAwMDAwMDAwMA==/"),
                    ]),
                ])
            ),
            CapabilityFixture(
                name: "readback_unknown_when_composer_not_cleared",
                mode: "verify_readback",
                params: ["threadId": .string("2-MTcwMDAwMDAwMDAwMA=="), "text": .string("Hello")],
                rawPayload: .object([
                    "domReadback": .object([
                        "messageFound": .bool(true),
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

    // MARK: - 30. linkedin.company.list@1

    public static let linkedInCompanyListV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("linkedin.company.list@1"),
            summary: "List LinkedIn Company Pages administered by the signed-in viewer (or resolve a company slug to its numeric companyId).",
            allowedOrigins: [linkedInOrigin],
            entryPathTemplate: "/feed/",
            safety: .read,
            subjectProbe: linkedInSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "slug",
                    type: .string,
                    required: false,
                    summary: "Optional company universalName slug (for example example-labs) to resolve instead of listing all administered pages."
                ),
                CapabilityParamSpec(
                    name: "maxItems",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of company pages to return (1-50).",
                    defaultValue: .int(50)
                ),
            ],
            rung1: Rung1Spec(
                warmFetchEnabled: true,
                cookieMirrors: linkedInCookieMirrors
            ),
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(cssSelector: "body"),
                    settleMs: 800,
                    timeoutMs: 10_000
                )
            ],
            rung2DomExtractorJS: linkedInCompanyListDomExtractorJS
        ),
        moduleSource: linkedInCompanyListModuleJS,
        fixtures: [
            CapabilityFixture(
                name: "admin_companies_warm_fetch_ok",
                mode: "project_network",
                params: ["maxItems": .int(50)],
                rawPayload: .array([
                    .object([
                        "url": .string("https://www.linkedin.com/voyager/api/organization/companies?q=admin&count=50"),
                        "status": .int(200),
                        "body": .object([
                            "data": .object([
                                "*elements": .array([.string("urn:li:fs_normalized_company:1000001")])
                            ]),
                            "included": .array([
                                .object([
                                    "$type": .string("com.linkedin.voyager.common.FollowingInfo"),
                                    "entityUrn": .string("urn:li:fs_followingInfo:urn:li:company:1000001"),
                                    "followerCount": .int(128),
                                ]),
                                .object([
                                    "$type": .string("com.linkedin.voyager.organization.Company"),
                                    "entityUrn": .string("urn:li:fs_normalized_company:1000001"),
                                    "universalName": .string("example-labs"),
                                    "name": .string("Example Labs"),
                                    "staffCount": .int(12),
                                    "*followingInfo": .string("urn:li:fs_followingInfo:urn:li:company:1000001"),
                                    "eligibleForInviteToFollow": .bool(true),
                                ]),
                            ]),
                        ]),
                    ])
                ]),
                expectedInspectedCount: 1,
                expectedOutput: .object([
                    "items": .array([
                        .object([
                            "companyId": .string("1000001"),
                            "slug": .string("example-labs"),
                            "name": .string("Example Labs"),
                            "followerCount": .int(128),
                            "staffCount": .int(12),
                            "eligibleForInviteToFollow": .bool(true),
                            "url": .string("https://www.linkedin.com/company/example-labs/"),
                            "adminUrl": .string("https://www.linkedin.com/company/1000001/admin/dashboard/"),
                        ])
                    ])
                ])
            ),
            CapabilityFixture(
                name: "schema_drift_fails_closed",
                mode: "project_network",
                params: ["maxItems": .int(50)],
                rawPayload: .array([
                    .object([
                        "url": .string("https://www.linkedin.com/voyager/api/organization/companies?q=admin&count=50"),
                        "status": .int(200),
                        "body": .object(["unexpected": .bool(true)]),
                    ])
                ]),
                expectedOutput: .object([
                    "ok": .bool(false),
                    "reason": .string("linkedin_company_list_schema_drift"),
                ])
            ),
        ]
    )

    // MARK: - 31. linkedin.company.followers.read@1

    public static let linkedInCompanyFollowersReadV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("linkedin.company.followers.read@1"),
            summary: "Read follower highlights, demographics, and follower profiles (people or pages) for an administered LinkedIn Company Page.",
            allowedOrigins: [linkedInOrigin],
            entryPathTemplate: "/company/{{companyId}}/admin/analytics/followers/",
            safety: .read,
            subjectProbe: linkedInSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "companyId",
                    type: .string,
                    required: true,
                    summary: "Numeric LinkedIn company ID from linkedin.company.list@1."
                ),
                CapabilityParamSpec(
                    name: "maxItems",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of followers to return (1-100).",
                    defaultValue: .int(20)
                ),
                CapabilityParamSpec(
                    name: "followerType",
                    type: .string,
                    required: false,
                    summary: "Follower tab to read: people or pages.",
                    defaultValue: .string("people")
                ),
                CapabilityParamSpec(
                    name: "loadMoreClicks",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of Show more results clicks inside the follower modal (0-10).",
                    defaultValue: .int(1)
                ),
            ],
            rung1: nil,
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: ".org-view-page-followers-module__show-all-followers-btn, .org-followers-analytics-v2, main"
                    ),
                    settleMs: 1_200,
                    timeoutMs: 12_000
                )
            ],
            rung2DomExtractorJS: linkedInCompanyFollowersDomExtractorJS
        ),
        moduleSource: linkedInCompanyFollowersModuleJS,
        fixtures: [
            CapabilityFixture(
                name: "followers_analytics_and_list_ok",
                mode: "project_dom",
                params: ["companyId": .string("1000001"), "maxItems": .int(10), "followerType": .string("people")],
                rawPayload: .object([
                    "pageMatchesCompany": .bool(true),
                    "analyticsContainerFound": .bool(true),
                    "companyName": .string("Example Labs"),
                    "totalFollowers": .int(128),
                    "newFollowers": .int(14),
                    "modalFound": .bool(true),
                    "followers": .array([
                        .object([
                            "name": .string("Grace Hopper"),
                            "handle": .string("grace-hopper"),
                            "profileUrl": .string("https://www.linkedin.com/in/grace-hopper/"),
                            "connectionDegree": .string("1st"),
                            "headline": .string("Compiler Architect"),
                            "followedLabel": .string("December 2026"),
                            "entityType": .string("people"),
                        ])
                    ]),
                ]),
                expectedInspectedCount: 1,
                expectedOutput: .object([
                    "companyId": .string("1000001"),
                    "companyName": .string("Example Labs"),
                    "followerType": .string("people"),
                    "analytics": .object([
                        "totalFollowers": .int(128),
                        "newFollowers": .int(14),
                    ]),
                    "followers": .array([
                        .object([
                            "name": .string("Grace Hopper"),
                            "handle": .string("grace-hopper"),
                            "profileUrl": .string("https://www.linkedin.com/in/grace-hopper/"),
                            "connectionDegree": .string("1st"),
                            "headline": .string("Compiler Architect"),
                            "followedLabel": .string("December 2026"),
                            "entityType": .string("people"),
                        ])
                    ]),
                ])
            ),
            CapabilityFixture(
                name: "followers_fails_closed_on_company_mismatch",
                mode: "project_dom",
                params: ["companyId": .string("1000001")],
                rawPayload: .object([
                    "pageMatchesCompany": .bool(false),
                    "analyticsContainerFound": .bool(false),
                    "modalFound": .bool(false),
                    "followers": .array([]),
                ]),
                expectedOutput: .object([
                    "ok": .bool(false),
                    "reason": .string("Active LinkedIn tab is not on the requested company page follower analytics view."),
                ])
            ),
        ]
    )

    // MARK: - 32. linkedin.company.invitable.read@1

    public static let linkedInCompanyInvitableReadV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("linkedin.company.invitable.read@1"),
            summary: "List 1st-degree connections eligible to be invited to follow an administered LinkedIn Company Page along with monthly invite credit balance.",
            allowedOrigins: [linkedInOrigin],
            entryPathTemplate: "/company/{{companyId}}/admin/analytics/followers/?invite=true",
            safety: .read,
            subjectProbe: linkedInSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "companyId",
                    type: .string,
                    required: true,
                    summary: "Numeric LinkedIn company ID from linkedin.company.list@1."
                ),
                CapabilityParamSpec(
                    name: "query",
                    type: .string,
                    required: false,
                    summary: "Optional name search filter inside the invite connections dialog."
                ),
                CapabilityParamSpec(
                    name: "filter",
                    type: .string,
                    required: false,
                    summary: "Connection pool filter: connections or similar_pages.",
                    defaultValue: .string("connections")
                ),
                CapabilityParamSpec(
                    name: "maxItems",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of connections to return (1-100).",
                    defaultValue: .int(25)
                ),
                CapabilityParamSpec(
                    name: "loadMoreClicks",
                    type: .integer,
                    required: false,
                    summary: "Maximum number of Show more results clicks inside the invite modal (0-10).",
                    defaultValue: .int(1)
                ),
            ],
            rung1: nil,
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(cssSelector: ".org-invite-to-follow-picker__modal, body"),
                    settleMs: 1_200,
                    timeoutMs: 12_000
                )
            ],
            rung2DomExtractorJS: linkedInCompanyInvitableDomExtractorJS
        ),
        moduleSource: linkedInCompanyInvitableModuleJS,
        fixtures: [
            CapabilityFixture(
                name: "invitable_connections_and_credits_ok",
                mode: "project_dom",
                params: ["companyId": .string("1000001"), "maxItems": .int(25), "filter": .string("connections")],
                rawPayload: .object([
                    "pageMatchesCompany": .bool(true),
                    "modalFound": .bool(true),
                    "companyName": .string("Example Labs"),
                    "creditsAvailable": .int(180),
                    "creditsTotal": .int(250),
                    "creditRefillDate": .string("January 1, 2027"),
                    "items": .array([
                        .object([
                            "profileId": .string("ACoAA0000000002"),
                            "checkboxId": .string("invitee-picker-connection-item-ACoAA0000000002-checkbox-right"),
                            "name": .string("Grace Hopper"),
                            "headline": .string("Compiler Architect"),
                            "eligible": .bool(true),
                            "checked": .bool(false),
                            "statusLabel": .string(""),
                        ])
                    ]),
                ]),
                expectedInspectedCount: 1,
                expectedOutput: .object([
                    "companyId": .string("1000001"),
                    "companyName": .string("Example Labs"),
                    "filter": .string("connections"),
                    "creditsAvailable": .int(180),
                    "creditsTotal": .int(250),
                    "creditRefillDate": .string("January 1, 2027"),
                    "items": .array([
                        .object([
                            "profileId": .string("ACoAA0000000002"),
                            "checkboxId": .string("invitee-picker-connection-item-ACoAA0000000002-checkbox-right"),
                            "name": .string("Grace Hopper"),
                            "headline": .string("Compiler Architect"),
                            "eligible": .bool(true),
                            "checked": .bool(false),
                            "statusLabel": .string(""),
                        ])
                    ]),
                ])
            ),
            CapabilityFixture(
                name: "invitable_fails_closed_when_modal_missing",
                mode: "project_dom",
                params: ["companyId": .string("1000001")],
                rawPayload: .object([
                    "pageMatchesCompany": .bool(true),
                    "modalFound": .bool(false),
                    "items": .array([]),
                ]),
                expectedOutput: .object([
                    "ok": .bool(false),
                    "reason": .string("LinkedIn invite-to-follow dialog did not open for this company page."),
                ])
            ),
        ]
    )

    // MARK: - 33. linkedin.company.invite_followers@1

    public static let linkedInCompanyInviteFollowersV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("linkedin.company.invite_followers@1"),
            summary: "Invite 1 to 25 eligible 1st-degree connections to follow an administered LinkedIn Company Page after credit balance and target verification.",
            allowedOrigins: [linkedInOrigin],
            entryPathTemplate: "/company/{{companyId}}/admin/analytics/followers/?invite=true",
            safety: .writeConfirmed,
            subjectProbe: linkedInSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "companyId",
                    type: .string,
                    required: true,
                    summary: "Numeric LinkedIn company ID from linkedin.company.list@1."
                ),
                CapabilityParamSpec(
                    name: "profileIds",
                    type: .string,
                    required: true,
                    summary: "Comma-separated list of 1 to 25 profileId values from linkedin.company.invitable.read@1."
                ),
                CapabilityParamSpec(
                    name: "query",
                    type: .string,
                    required: false,
                    summary: "Optional search query entered into the invite dialog before selecting checkboxes."
                ),
            ],
            rung1: nil,
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(cssSelector: ".org-invite-to-follow-picker__modal"),
                    settleMs: 400,
                    timeoutMs: 12_000
                ),
                CapabilityUIStep(
                    kind: .fill,
                    locator: SemanticLocator(
                        cssSelector: "input[placeholder='Search connections by name'], input[aria-label*='Search connections' i]",
                        scopeSelector: ".org-invite-to-follow-picker__modal"
                    ),
                    paramName: "query",
                    settleMs: 1_000,
                    whenParam: "query"
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        elementId: "invitee-picker-connection-item-{{item}}-checkbox-right",
                        scopeSelector: ".org-invite-to-follow-picker__modal"
                    ),
                    paramName: "normalizedProfileIds",
                    settleMs: 150
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        cssSelector: "button.artdeco-button--primary:not([disabled]):not([aria-disabled='true'])",
                        scopeSelector: ".org-invite-to-follow-picker__modal"
                    ),
                    settleMs: 1_800
                ),
            ],
            writePreflightDomJS: linkedInCompanyInvitePreflightDomJS,
            writeReadbackDomJS: linkedInCompanyInviteReadbackDomJS
        ),
        moduleSource: linkedInCompanyInviteModuleJS,
        fixtures: [
            CapabilityFixture(
                name: "preflight_ok_with_credits_and_eligible_targets",
                mode: "verify_preflight",
                params: [
                    "companyId": .string("1000001"),
                    "profileIds": .string("ACoAA0000000002, ACoAA0000000003"),
                ],
                rawPayload: .object([
                    "dom": .object([
                        "pageMatchesCompany": .bool(true),
                        "modalFound": .bool(true),
                        "companyName": .string("Example Labs"),
                        "creditsAvailable": .int(180),
                        "creditsTotal": .int(250),
                        "targets": .array([
                            .object([
                                "profileId": .string("ACoAA0000000002"),
                                "found": .bool(true),
                                "visible": .bool(true),
                                "disabled": .bool(false),
                                "checked": .bool(false),
                                "name": .string("Grace Hopper"),
                            ]),
                            .object([
                                "profileId": .string("ACoAA0000000003"),
                                "found": .bool(true),
                                "visible": .bool(true),
                                "disabled": .bool(false),
                                "checked": .bool(false),
                                "name": .string("Alan Turing"),
                            ]),
                        ]),
                    ])
                ]),
                expectedOutput: .object([
                    "ok": .bool(true),
                    "resolved": .object([
                        "companyId": .string("1000001"),
                        "normalizedProfileIds": .string("ACoAA0000000002,ACoAA0000000003"),
                    ]),
                    "summaryDetail": .string("Invite 2 connections (Grace Hopper, Alan Turing) to follow Example Labs (180 -> 178/250 credits)"),
                ])
            ),
            CapabilityFixture(
                name: "preflight_blocks_insufficient_credits",
                mode: "verify_preflight",
                params: [
                    "companyId": .string("1000001"),
                    "profileIds": .string("ACoAA0000000002,ACoAA0000000003"),
                ],
                rawPayload: .object([
                    "dom": .object([
                        "pageMatchesCompany": .bool(true),
                        "modalFound": .bool(true),
                        "companyName": .string("Example Labs"),
                        "creditsAvailable": .int(1),
                        "creditsTotal": .int(250),
                        "targets": .array([
                            .object(["profileId": .string("ACoAA0000000002"), "found": .bool(true), "visible": .bool(true), "disabled": .bool(false), "checked": .bool(false), "name": .string("Grace Hopper")]),
                            .object(["profileId": .string("ACoAA0000000003"), "found": .bool(true), "visible": .bool(true), "disabled": .bool(false), "checked": .bool(false), "name": .string("Alan Turing")]),
                        ]),
                    ])
                ]),
                expectedOutput: .object([
                    "ok": .bool(false),
                    "reason": .string("Insufficient LinkedIn invite credits (1 available, 2 requested)."),
                ])
            ),
            CapabilityFixture(
                name: "preflight_blocks_disabled_or_missing_target",
                mode: "verify_preflight",
                params: [
                    "companyId": .string("1000001"),
                    "profileIds": .string("ACoAA0000000002"),
                ],
                rawPayload: .object([
                    "dom": .object([
                        "pageMatchesCompany": .bool(true),
                        "modalFound": .bool(true),
                        "creditsAvailable": .int(50),
                        "creditsTotal": .int(250),
                        "targets": .array([
                            .object(["profileId": .string("ACoAA0000000002"), "found": .bool(true), "visible": .bool(true), "disabled": .bool(true), "checked": .bool(false), "name": .string("Grace Hopper")]),
                        ]),
                    ])
                ]),
                expectedOutput: .object([
                    "ok": .bool(false),
                    "reason": .string("Connection ACoAA0000000002 is already following or already invited (checkbox disabled)."),
                ])
            ),
            CapabilityFixture(
                name: "readback_applied_on_modal_close_and_toast",
                mode: "verify_readback",
                params: [
                    "companyId": .string("1000001"),
                    "profileIds": .string("ACoAA0000000002"),
                ],
                rawPayload: .object([
                    "domReadback": .object([
                        "modalClosed": .bool(true),
                        "successToast": .bool(true),
                        "errorAlert": .string(""),
                    ])
                ]),
                expectedOutput: .object([
                    "status": .string("applied"),
                    "output": .object([
                        "invited": .bool(true),
                        "companyId": .string("1000001"),
                        "invitedCount": .int(1),
                    ]),
                ])
            ),
        ]
    )

    // MARK: - 34. linkedin.company.post.create@1

    public static let linkedInCompanyPostCreateV1: CapabilityPackage = makeBuiltIn(
        manifest: CapabilityManifest(
            id: makeId("linkedin.company.post.create@1"),
            summary: "Publish a new post as an administered LinkedIn Company Page (with optional local image or video attachments) after human confirmation.",
            allowedOrigins: [linkedInOrigin],
            entryPathTemplate: "/company/{{companyId}}/admin/dashboard/",
            safety: .writeConfirmed,
            subjectProbe: linkedInSubjectProbe,
            parameters: [
                CapabilityParamSpec(
                    name: "companyId",
                    type: .string,
                    required: true,
                    summary: "Numeric LinkedIn company ID from linkedin.company.list@1."
                ),
                CapabilityParamSpec(
                    name: "text",
                    type: .string,
                    required: true,
                    summary: "Post body text to publish as the company page (1-3000 characters)."
                ),
            ],
            rung1: nil,
            rung2Steps: [
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(cssSelector: "a[href*='/company/{{companyId}}/admin'][href*='share=true']"),
                    settleMs: 300,
                    timeoutMs: 12_000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(cssSelector: "a[href*='/company/{{companyId}}/admin'][href*='share=true']"),
                    settleMs: 1_200
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: ".ql-editor[role='textbox']",
                        scopeSelector: ".share-box-v2__modal"
                    ),
                    settleMs: 300,
                    timeoutMs: 10_000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        cssSelector: "button[aria-label='Add media']",
                        scopeSelector: ".share-box-v2__modal"
                    ),
                    settleMs: 800,
                    onlyWhenAttachmentsPresent: true,
                    suppressFilePicker: true
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(elementId: "media-editor-file-selector__file-input"),
                    settleMs: 200,
                    timeoutMs: 8_000,
                    onlyWhenAttachmentsPresent: true
                ),
                CapabilityUIStep(
                    kind: .attachFiles,
                    locator: SemanticLocator(elementId: "media-editor-file-selector__file-input"),
                    value: ".share-box-v2__modal button.share-box-footer__primary-btn:not([disabled]), .share-box-v2__modal img[src^='blob:'], .share-box-v2__modal video",
                    settleMs: 600,
                    timeoutMs: 25_000,
                    onlyWhenAttachmentsPresent: true
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        role: "button",
                        name: "Next",
                        scopeSelector: ".share-box-v2__modal"
                    ),
                    settleMs: 800,
                    onlyWhenAttachmentsPresent: true
                ),
                CapabilityUIStep(
                    kind: .fill,
                    locator: SemanticLocator(
                        cssSelector: ".ql-editor[role='textbox']",
                        scopeSelector: ".share-box-v2__modal"
                    ),
                    paramName: "text",
                    settleMs: 400
                ),
                CapabilityUIStep(
                    kind: .waitFor,
                    locator: SemanticLocator(
                        cssSelector: "button.share-actions__primary-action:not([disabled]):not([aria-disabled='true'])",
                        scopeSelector: ".share-box-v2__modal"
                    ),
                    settleMs: 100,
                    timeoutMs: 10_000
                ),
                CapabilityUIStep(
                    kind: .click,
                    locator: SemanticLocator(
                        cssSelector: "button.share-actions__primary-action:not([disabled]):not([aria-disabled='true'])",
                        scopeSelector: ".share-box-v2__modal"
                    ),
                    settleMs: 2_000
                ),
            ],
            writePreflightDomJS: linkedInCompanyPostPreflightDomJS,
            writeReadbackDomJS: linkedInCompanyPostReadbackDomJS,
            allowsAttachments: true
        ),
        moduleSource: linkedInCompanyPostModuleJS,
        fixtures: [
            CapabilityFixture(
                name: "company_post_preflight_ok",
                mode: "verify_preflight",
                params: [
                    "companyId": .string("1000001"),
                    "text": .string("Shipping our latest engineering update."),
                ],
                rawPayload: .object([
                    "dom": .object([
                        "pageMatchesCompany": .bool(true),
                        "shareTriggerFound": .bool(true),
                        "companyName": .string("Example Labs"),
                    ])
                ]),
                expectedOutput: .object([
                    "ok": .bool(true),
                    "resolved": .object([
                        "companyId": .string("1000001"),
                    ]),
                    "summaryDetail": .string("Publish company post as Example Labs (company 1000001)"),
                ])
            ),
            CapabilityFixture(
                name: "company_post_preflight_blocks_wrong_page",
                mode: "verify_preflight",
                params: [
                    "companyId": .string("1000001"),
                    "text": .string("Update"),
                ],
                rawPayload: .object([
                    "dom": .object([
                        "pageMatchesCompany": .bool(false),
                        "shareTriggerFound": .bool(false),
                        "companyName": .string(""),
                    ])
                ]),
                expectedOutput: .object([
                    "ok": .bool(false),
                    "reason": .string("Active LinkedIn tab is not on the requested company page admin dashboard."),
                ])
            ),
            CapabilityFixture(
                name: "company_post_readback_applied",
                mode: "verify_readback",
                params: [
                    "companyId": .string("1000001"),
                    "text": .string("Shipping our latest engineering update."),
                ],
                rawPayload: .object([
                    "domReadback": .object([
                        "modalClosed": .bool(true),
                        "successToast": .bool(true),
                        "postUrl": .string("https://www.linkedin.com/feed/update/urn:li:activity:7000000000000000099/"),
                        "errorAlert": .string(""),
                    ])
                ]),
                expectedOutput: .object([
                    "status": .string("applied"),
                    "output": .object([
                        "posted": .bool(true),
                        "companyId": .string("1000001"),
                        "postUrl": .string("https://www.linkedin.com/feed/update/urn:li:activity:7000000000000000099/"),
                    ]),
                ])
            ),
        ]
    )

    // MARK: - Shared Helpers for LinkedIn DMs & Company Pages

    private static let linkedInAdminSharedJS: String = #"""
    function safeDecode(raw) {
      try { return decodeURIComponent(String(raw || '')); } catch (_) { return String(raw || ''); }
    }
    function validateCompanyId(raw) {
      const s = String(raw || '').trim();
      return /^[0-9]{1,20}$/.test(s) ? s : '';
    }
    function validateThreadId(raw) {
      const s = String(raw || '').trim();
      if (!s || /^urn:/i.test(s)) return '';
      return /^[A-Za-z0-9_=-]{4,200}$/.test(s) ? s : '';
    }
    function extractThreadId(urnOrUrl) {
      const s = safeDecode(urnOrUrl).trim();
      if (!s) return '';
      const prefixMatch = s.match(/urn:li:messagingThread:([A-Za-z0-9_=-]{4,200})/);
      if (prefixMatch && prefixMatch[1]) return prefixMatch[1];
      const pathMatch = s.match(/\/thread\/([A-Za-z0-9_=-]{4,200})(?:\/|$|\?)/);
      if (pathMatch && pathMatch[1]) return pathMatch[1];
      const tupleMatch = s.match(/,\s*(2-[A-Za-z0-9_=-]{4,200})\)/);
      if (tupleMatch && tupleMatch[1]) return tupleMatch[1];
      return '';
    }
    function parseHandleFromProfileUrl(url) {
      const m = String(url || '').match(/\/in\/([^/?#]+)/i);
      return m && m[1] ? safeDecode(m[1]) : '';
    }
    function mapDistance(raw) {
      const s = String(raw || '').trim().toUpperCase();
      if (s === 'DISTANCE_1' || s === '1ST') return '1st';
      if (s === 'DISTANCE_2' || s === '2ND') return '2nd';
      if (s === 'DISTANCE_3' || s === '3RD') return '3rd';
      if (s === 'SELF') return 'self';
      return '';
    }
    function memberName(member) {
      if (!member || typeof member !== 'object') return '';
      const first = typeof member.firstName === 'string'
        ? member.firstName
        : String((member.firstName && member.firstName.text) || '');
      const last = typeof member.lastName === 'string'
        ? member.lastName
        : String((member.lastName && member.lastName.text) || '');
      return (first + ' ' + last).trim();
    }
    function mapParticipant(p) {
      if (!p || typeof p !== 'object') return null;
      const pt = p.participantType || {};
      if (pt.member && typeof pt.member === 'object') {
        const m = pt.member;
        const profileUrl = String(m.profileUrl || '');
        const headline = typeof m.headline === 'string' ? m.headline : String((m.headline && m.headline.text) || '');
        return {
          name: memberName(m),
          handle: parseHandleFromProfileUrl(profileUrl),
          profileUrl,
          headline: headline.trim(),
          distance: mapDistance(m.distance),
          isCompany: false
        };
      }
      if (pt.organization && typeof pt.organization === 'object') {
        const org = pt.organization;
        const name = typeof org.name === 'string' ? org.name : String((org.name && org.name.text) || '');
        const profileUrl = String(org.pageUrl || org.url || '');
        return {
          name: name.trim(),
          handle: '',
          profileUrl,
          headline: '',
          distance: '',
          isCompany: true
        };
      }
      return null;
    }
    function findElementsByKeyPrefix(data, prefix) {
      if (!data || typeof data !== 'object') return null;
      for (const k of Object.keys(data)) {
        if (k.startsWith(prefix)) {
          const node = data[k];
          if (node && typeof node === 'object' && Array.isArray(node.elements)) {
            return node.elements;
          }
        }
      }
      return null;
    }
    function toFiniteIntOrNull(v) {
      if (v === null || v === undefined || typeof v === 'boolean') return null;
      if (typeof v === 'string' && v.trim() === '') return null;
      const n = Number(v);
      return Number.isFinite(n) ? Math.floor(n) : null;
    }
    function urlMatchesMailbox(decodedUrl, companyId) {
      if (companyId) {
        if (/fsd_pageMailbox:[0-9]+/.test(decodedUrl)) return true;
        const re = new RegExp('(?:fsd_company|company|fsd_organizationalPage|organizationalPage):' + companyId + '(?:[^0-9]|$)');
        return re.test(decodedUrl);
      }
      return !/(?:fsd_pageMailbox|fsd_company|company|fsd_organizationalPage|organizationalPage):[0-9]+/.test(decodedUrl);
    }
    function extractPageMailboxId(decodedUrl) {
      const m = decodedUrl.match(/fsd_pageMailbox:([0-9]+)/);
      return m && m[1] ? m[1] : '';
    }
    function pathMatchesLinkedInThread(pathname, threadId, companyId) {
      const p = safeDecode(pathname);
      if (companyId) {
        const m = p.match(/^\/company\/([0-9]+)\/admin\/inbox\/thread\/([^/?#]+)\/?$/);
        return Boolean(m && m[1] === companyId && m[2] === threadId);
      }
      const m = p.match(/^\/messaging\/thread\/([^/?#]+)\/?$/);
      return Boolean(m && m[1] === threadId);
    }
    """#

    private static let linkedInDomHelperJS: String = #"""
    const isVisibleEl = (el) => {
      if (!el || el.nodeType !== 1) return false;
      const st = window.getComputedStyle(el);
      if (!st || st.display === 'none' || st.visibility === 'hidden') return false;
      if (el.hasAttribute('hidden') || el.getAttribute('aria-hidden') === 'true') return false;
      const r = el.getBoundingClientRect();
      return r.width > 0 && r.height > 0;
    };
    const safeDecodePath = () => {
      try { return decodeURIComponent(location.pathname || ''); } catch (_) { return String(location.pathname || ''); }
    };
    const matchesCompanyAdminPath = (decodedPath, companyId, requiredSubpath) => {
      if (!/^[0-9]{1,20}$/.test(companyId)) return false;
      const m = decodedPath.match(/^\/company\/([0-9]{1,20})\/admin(\/.*)?$/);
      if (!m || m[1] !== companyId) return false;
      if (!requiredSubpath) return true;
      const rest = m[2] || '';
      return rest === requiredSubpath || rest.startsWith(requiredSubpath + '/');
    };
    const findVisibleErrorAlert = () => {
      const els = Array.from(document.querySelectorAll('[role="alert"], .artdeco-toast-item--error, .artdeco-inline-feedback--error')).filter(isVisibleEl);
      for (const el of els) {
        const txt = String(el.innerText || '').trim();
        if (txt && /(error|fail|could not|cannot|unable|limit|invalid|something went wrong|try again|unavailable)/i.test(txt)) {
          return txt.slice(0, 200);
        }
      }
      return '';
    };
    const setReactOrEmberInput = (input, val) => {
      input.focus();
      const desc = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value');
      if (desc && desc.set) {
        desc.set.call(input, val);
      } else {
        input.value = val;
      }
      input.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
      input.dispatchEvent(new Event('change', { bubbles: true, composed: true }));
    };
    """#

    // MARK: - LinkedIn DM Inbox Extractor & Transform

    private static let linkedInDmInboxDomExtractorJS: String = linkedInDomHelperJS + #"""
    const companyId = String((params && params.companyId) || '').trim();
    const decodedPath = safeDecodePath();
    const pageMatchesMailbox = companyId
      ? matchesCompanyAdminPath(decodedPath, companyId, '/inbox')
      : /^\/messaging(?:\/|$)/.test(decodedPath);

    const scopeRoot = companyId
      ? (document.querySelector('.org-inbox-scaffold, .org-inbox-scaffold__list, .org-inbox-thread__container') || document.querySelector('main'))
      : document.querySelector('main');
    const notOverlay = (el) => Boolean(el && !el.closest('#msg-overlay'));
    const listEl = scopeRoot
      ? (Array.from(scopeRoot.querySelectorAll(
          companyId
            ? '.org-inbox-scaffold__list, .org-inbox-thread__container, ul[aria-label*="Messaging" i], .msg-conversation-listitem'
            : '.msg-conversations-container__conversations-list, ul[aria-label*="Messaging" i], .msg-conversation-listitem'
        )).find(notOverlay) || null)
      : null;
    const containerFound = Boolean(
      listEl || (scopeRoot && Array.from(scopeRoot.querySelectorAll(
        companyId ? '.org-inbox-thread__container' : '.msg-s-message-list'
      )).some(notOverlay))
    );
    const rows = scopeRoot
      ? Array.from(scopeRoot.querySelectorAll('li.msg-conversation-listitem')).filter(notOverlay)
      : [];
    const items = [];
    for (const row of rows) {
      const nameEl = row.querySelector('.msg-conversation-listitem__participant-names, h3');
      const snippetEl = row.querySelector('.msg-conversation-card__message-snippet, p');
      const timeEl = row.querySelector('time.msg-conversation-listitem__time-stamp, time');
      const unreadBadge = row.querySelector('.notification-badge__count, .msg-conversation-card__unread-count');
      const linkEl = row.querySelector('a[href*="/thread/"]');
      const href = linkEl ? String(linkEl.getAttribute('href') || '') : '';
      let threadId = '';
      const hm = href.match(/\/thread\/([^/?#]+)/);
      if (hm && hm[1]) {
        try { threadId = decodeURIComponent(hm[1]); } catch (_) { threadId = hm[1]; }
      }
      const unreadCount = unreadBadge ? (parseInt(String(unreadBadge.innerText || '0').trim(), 10) || 1) : 0;
      const isUnread = unreadCount > 0 || row.classList.contains('msg-conversation-listitem--unread');
      items.push({
        threadId,
        title: nameEl ? String(nameEl.innerText || '').trim() : '',
        snippet: snippetEl ? String(snippetEl.innerText || '').trim() : '',
        timeLabel: timeEl ? String(timeEl.innerText || '').trim() : '',
        unread: isUnread,
        unreadCount
      });
    }
    return {
      url: location.href,
      pageMatchesMailbox,
      containerFound,
      items
    };
    """#

    private static let linkedInDmInboxModuleJS: String = linkedInAdminSharedJS + #"""
    export function transform(envelope) {
      if (!envelope) return { ok: false, reason: 'missing_envelope' };
      const params = envelope.params || {};
      const parsedMax = Number(params.maxItems);
      const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) && parsedMax > 0 ? Math.floor(parsedMax) : 20, 50));
      const unreadOnly = params.unreadOnly === true || String(params.unreadOnly || '').toLowerCase() === 'true';
      const rawCompany = String(params.companyId || '').trim();
      const companyId = rawCompany ? validateCompanyId(rawCompany) : '';
      if (rawCompany && !companyId) {
        return { ok: false, reason: 'companyId must be a numeric LinkedIn organization ID.' };
      }
      const mailbox = companyId ? ('company:' + companyId) : 'personal';

      if (envelope.mode === 'project_network') {
        const exchanges = Array.isArray(envelope.payload) ? envelope.payload : [];
        const byId = new Map();
        const matchedPageMailboxes = new Set();
        let sawExplicitCompanyUrn = false;
        let sawValidContainer = false;
        for (const ex of exchanges) {
          if (!ex || Number(ex.status) !== 200 || !ex.body || typeof ex.body !== 'object') continue;
          const decodedUrl = safeDecode(ex.url || '');
          if (!decodedUrl.includes('messengerConversations')) continue;
          if (!urlMatchesMailbox(decodedUrl, companyId)) continue;
          const elements = findElementsByKeyPrefix(ex.body.data, 'messengerConversations');
          if (!Array.isArray(elements)) continue;
          if (companyId) {
            const pmb = extractPageMailboxId(decodedUrl);
            if (pmb) matchedPageMailboxes.add(pmb);
            const explicitRe = new RegExp('(?:fsd_company|company|fsd_organizationalPage|organizationalPage):' + companyId + '(?:[^0-9]|$)');
            if (explicitRe.test(decodedUrl)) sawExplicitCompanyUrn = true;
          }
          sawValidContainer = true;
          for (const c of elements) {
            if (!c || typeof c !== 'object') continue;
            const threadId = extractThreadId(c.backendUrn || c.conversationUrl || c.entityUrn || '');
            if (!threadId || byId.has(threadId)) continue;
            const rawParts = Array.isArray(c.conversationParticipants) ? c.conversationParticipants : [];
            const participants = rawParts.map(mapParticipant).filter(Boolean);
            const title = String(c.title || '').trim()
              || participants.map((p) => p.name).filter(Boolean).join(', ')
              || threadId;
            const unreadCount = Number.isFinite(Number(c.unreadCount)) ? Math.max(0, Math.floor(Number(c.unreadCount))) : 0;
            const unread = unreadCount > 0 || c.read === false;
            const msgArr = c.messages && Array.isArray(c.messages.elements) ? c.messages.elements : [];
            const latest = msgArr[0] || null;
            let lastMessage = null;
            if (latest && typeof latest === 'object') {
              const senderMember = latest.sender && latest.sender.participantType && latest.sender.participantType.member;
              const senderOrg = latest.sender && latest.sender.participantType && latest.sender.participantType.organization;
              const sName = senderMember
                ? memberName(senderMember)
                : (senderOrg ? String((senderOrg.name && senderOrg.name.text) || senderOrg.name || '').trim() : '');
              const ts = Number(latest.deliveredAt);
              lastMessage = {
                text: String((latest.body && latest.body.text) || latest.subject || '').trim(),
                deliveredAtMs: Number.isFinite(ts) && ts > 0 ? Math.floor(ts) : null,
                senderName: sName
              };
            }
            const lastActivityNum = Number(c.lastActivityAt);
            const url = companyId
              ? ('https://www.linkedin.com/company/' + companyId + '/admin/inbox/thread/' + encodeURIComponent(threadId) + '/')
              : ('https://www.linkedin.com/messaging/thread/' + encodeURIComponent(threadId) + '/');
            byId.set(threadId, {
              threadId,
              threadUrn: String(c.backendUrn || c.entityUrn || ''),
              title,
              participants,
              unread,
              unreadCount,
              groupChat: Boolean(c.groupChat),
              lastActivityMs: Number.isFinite(lastActivityNum) && lastActivityNum > 0 ? Math.floor(lastActivityNum) : null,
              lastMessage,
              url,
              mailbox
            });
          }
        }
        if (!sawValidContainer) {
          return { ok: false, reason: 'linkedin_dm_inbox_schema_drift' };
        }
        if (companyId && matchedPageMailboxes.size > 1 && !sawExplicitCompanyUrn) {
          return { ok: false, reason: 'ambiguous_company_page_mailbox' };
        }
        let items = Array.from(byId.values());
        items.sort((a, b) => (b.lastActivityMs || 0) - (a.lastActivityMs || 0));
        if (unreadOnly) {
          items = items.filter((it) => it.unread === true);
        }
        items = items.slice(0, maxItems);
        return {
          ok: true,
          inspectedCount: items.length,
          output: { mailbox, items }
        };
      }

      if (envelope.mode === 'project_dom') {
        const raw = envelope.payload || {};
        if (raw.pageMatchesMailbox !== true) {
          return { ok: false, reason: 'Active LinkedIn tab does not match the requested messaging mailbox.' };
        }
        if (raw.containerFound !== true) {
          return { ok: false, reason: 'linkedin_dm_inbox_dom_unavailable' };
        }
        const rawItems = Array.isArray(raw.items) ? raw.items : [];
        let items = rawItems.map((it) => {
          const tid = String((it && it.threadId) || '').trim();
          const url = tid
            ? (companyId
              ? ('https://www.linkedin.com/company/' + companyId + '/admin/inbox/thread/' + encodeURIComponent(tid) + '/')
              : ('https://www.linkedin.com/messaging/thread/' + encodeURIComponent(tid) + '/'))
            : '';
          return {
            threadId: tid,
            threadUrn: tid ? ('urn:li:messagingThread:' + tid) : '',
            title: String((it && it.title) || '').trim(),
            participants: [],
            unread: Boolean(it && it.unread),
            unreadCount: Number((it && it.unreadCount) || 0),
            groupChat: false,
            lastActivityMs: null,
            lastMessage: {
              text: String((it && it.snippet) || '').trim(),
              deliveredAtMs: null,
              senderName: '',
              timeLabel: String((it && it.timeLabel) || '').trim()
            },
            url,
            mailbox
          };
        }).filter((it) => it.title || it.threadId);
        if (unreadOnly) {
          items = items.filter((it) => it.unread === true);
        }
        items = items.slice(0, maxItems);
        return {
          ok: true,
          inspectedCount: items.length,
          output: { mailbox, items }
        };
      }

      return { ok: false, reason: 'unsupported_mode' };
    }
    """#

    // MARK: - LinkedIn DM Thread Extractor & Transform

    private static let linkedInDmThreadDomExtractorJS: String = linkedInDomHelperJS + #"""
    const threadId = String((params && params.threadId) || '').trim();
    const companyId = String((params && params.companyId) || '').trim();
    const decodedPath = safeDecodePath();
    let pageMatchesThread = false;
    if (companyId) {
      const m = decodedPath.match(/^\/company\/([0-9]+)\/admin\/inbox\/thread\/([^/?#]+)\/?$/);
      pageMatchesThread = Boolean(m && m[1] === companyId && m[2] === threadId);
    } else {
      const m = decodedPath.match(/^\/messaging\/thread\/([^/?#]+)\/?$/);
      pageMatchesThread = Boolean(m && m[1] === threadId);
    }

    const scopeRoot = companyId
      ? document.querySelector('.org-inbox-thread__container')
      : document.querySelector('main');
    const notOverlay = (el) => Boolean(el && !el.closest('#msg-overlay'));
    const listEl = scopeRoot
      ? (companyId
        ? scopeRoot
        : (Array.from(scopeRoot.querySelectorAll('.msg-s-message-list, .msg-s-message-list-content')).find(notOverlay) || null))
      : null;
    const containerFound = Boolean(
      listEl || (scopeRoot && Array.from(scopeRoot.querySelectorAll(
        companyId ? 'textarea.org-inbox-thread-footer__contenteditable' : '.msg-form__contenteditable'
      )).some(notOverlay))
    );
    const eventEls = scopeRoot
      ? Array.from(scopeRoot.querySelectorAll('li.msg-s-message-list__event')).filter(notOverlay)
      : [];
    let currentSender = '';
    let currentHandle = '';
    let currentProfileUrl = '';
    let currentTimeLabel = '';
    const messages = [];
    for (let idx = 0; idx < eventEls.length; idx += 1) {
      const ev = eventEls[idx];
      const nameEl = ev.querySelector('.msg-s-message-group__name');
      if (nameEl) currentSender = String(nameEl.innerText || '').trim();
      const linkEl = ev.querySelector('.msg-s-message-group__profile-link, a[href*="/in/"]');
      if (linkEl) {
        const href = String(linkEl.getAttribute('href') || '');
        if (href) {
          try { currentProfileUrl = new URL(href, location.origin).href; } catch (_) {}
          const hm = href.match(/\/in\/([^/?#]+)/i);
          if (hm && hm[1]) currentHandle = hm[1];
        }
      }
      const timeEl = ev.querySelector('time.msg-s-message-group__timestamp, time');
      if (timeEl) currentTimeLabel = String(timeEl.innerText || '').trim();
      const bodyEl = ev.querySelector('.msg-s-event-listitem__body');
      const text = bodyEl ? String(bodyEl.innerText || '').trim() : '';
      if (!text) continue;
      messages.push({
        messageId: String(ev.getAttribute('data-event-urn') || ('dom-' + idx)),
        text,
        senderName: currentSender,
        senderHandle: currentHandle,
        senderProfileUrl: currentProfileUrl,
        timeLabel: currentTimeLabel
      });
    }
    return {
      url: location.href,
      pageMatchesThread,
      containerFound,
      messages
    };
    """#

    private static let linkedInDmThreadModuleJS: String = linkedInAdminSharedJS + #"""
    export function transform(envelope) {
      if (!envelope) return { ok: false, reason: 'missing_envelope' };
      const params = envelope.params || {};
      const threadId = validateThreadId(params.threadId);
      if (!threadId) {
        return { ok: false, reason: 'Provide a valid threadId from linkedin.dm.inbox.read@1 (without urn:li: prefix).' };
      }
      const rawCompany = String(params.companyId || '').trim();
      const companyId = rawCompany ? validateCompanyId(rawCompany) : '';
      if (rawCompany && !companyId) {
        return { ok: false, reason: 'companyId must be a numeric LinkedIn organization ID.' };
      }
      const parsedMax = Number(params.maxItems);
      const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) && parsedMax > 0 ? Math.floor(parsedMax) : 25, 100));
      const mailbox = companyId ? ('company:' + companyId) : 'personal';

      if (envelope.mode === 'project_network') {
        const exchanges = Array.isArray(envelope.payload) ? envelope.payload : [];
        const byId = new Map();
        const matchedPageMailboxes = new Set();
        let sawExplicitCompanyUrn = false;
        let sawValidContainer = false;
        const escapedTid = threadId.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
        const tidRe = new RegExp('(?:^|[:,/(])' + escapedTid + '(?:$|[,)/&])');

        for (const ex of exchanges) {
          if (!ex || Number(ex.status) !== 200 || !ex.body || typeof ex.body !== 'object') continue;
          const decodedUrl = safeDecode(ex.url || '');
          if (!decodedUrl.includes('messengerMessages')) continue;
          if (!tidRe.test(decodedUrl)) continue;
          if (!urlMatchesMailbox(decodedUrl, companyId)) continue;
          const elements = findElementsByKeyPrefix(ex.body.data, 'messengerMessages');
          if (!Array.isArray(elements)) continue;
          if (companyId) {
            const pmb = extractPageMailboxId(decodedUrl);
            if (pmb) matchedPageMailboxes.add(pmb);
            const explicitRe = new RegExp('(?:fsd_company|company|fsd_organizationalPage|organizationalPage):' + companyId + '(?:[^0-9]|$)');
            if (explicitRe.test(decodedUrl)) sawExplicitCompanyUrn = true;
          }
          sawValidContainer = true;
          for (const m of elements) {
            if (!m || typeof m !== 'object') continue;
            const messageId = String(m.entityUrn || m.backendUrn || '').trim();
            if (!messageId || byId.has(messageId)) continue;
            const sender = m.sender || {};
            const p = mapParticipant(sender);
            const ts = Number(m.deliveredAt);
            const text = String((m.body && m.body.text) || '').trim();
            const subject = String(m.subject || '').trim();
            byId.set(messageId, {
              messageId,
              text,
              subject,
              deliveredAtMs: Number.isFinite(ts) && ts > 0 ? Math.floor(ts) : null,
              senderName: p ? p.name : '',
              senderHandle: p ? p.handle : '',
              senderProfileUrl: p ? p.profileUrl : '',
              senderUrn: String(sender.hostIdentityUrn || '')
            });
          }
        }
        if (!sawValidContainer) {
          return { ok: false, reason: 'linkedin_dm_thread_schema_drift' };
        }
        if (companyId && matchedPageMailboxes.size > 1 && !sawExplicitCompanyUrn) {
          return { ok: false, reason: 'ambiguous_company_page_mailbox' };
        }
        const messages = Array.from(byId.values());
        messages.sort((a, b) => (a.deliveredAtMs || 0) - (b.deliveredAtMs || 0));
        const clipped = messages.slice(-maxItems);
        return {
          ok: true,
          inspectedCount: clipped.length,
          output: {
            threadId,
            mailbox,
            source: 'graphql',
            messages: clipped
          }
        };
      }

      if (envelope.mode === 'project_dom') {
        const raw = envelope.payload || {};
        if (raw.pageMatchesThread !== true) {
          return { ok: false, reason: 'Active LinkedIn tab does not match the requested threadId.' };
        }
        if (raw.containerFound !== true) {
          return { ok: false, reason: 'linkedin_dm_thread_dom_unavailable' };
        }
        const rawMsgs = Array.isArray(raw.messages) ? raw.messages : [];
        const clipped = rawMsgs.slice(-maxItems).map((m) => ({
          messageId: String((m && m.messageId) || ''),
          text: String((m && m.text) || ''),
          subject: '',
          deliveredAtMs: null,
          senderName: String((m && m.senderName) || ''),
          senderHandle: String((m && m.senderHandle) || ''),
          senderProfileUrl: String((m && m.senderProfileUrl) || ''),
          timeLabel: String((m && m.timeLabel) || '')
        }));
        return {
          ok: true,
          inspectedCount: clipped.length,
          output: {
            threadId,
            mailbox,
            source: 'dom',
            messages: clipped
          }
        };
      }

      return { ok: false, reason: 'unsupported_mode' };
    }
    """#

    // MARK: - LinkedIn DM Send Preflight, Readback & Transform

    private static let linkedInDmSendPreflightDomJS: String = linkedInDomHelperJS + #"""
    const threadId = String((params && params.threadId) || '').trim();
    const companyId = String((params && params.companyId) || '').trim();

    const getScopeRoot = () => (
      companyId
        ? document.querySelector('.org-inbox-thread__container')
        : document.querySelector('main')
    );
    const composerSelector = companyId
      ? 'textarea.org-inbox-thread-footer__contenteditable'
      : '.msg-form__contenteditable[role="textbox"]';

    for (let i = 0; i < 16; i += 1) {
      const sr = getScopeRoot();
      if (sr && sr.querySelector(composerSelector)) break;
      await new Promise((r) => setTimeout(r, 250));
    }

    const decodedPath = safeDecodePath();
    let pageMatchesThread = false;
    if (companyId) {
      const m = decodedPath.match(/^\/company\/([0-9]+)\/admin\/inbox\/thread\/([^/?#]+)\/?$/);
      pageMatchesThread = Boolean(/^[0-9]{1,20}$/.test(companyId) && m && m[1] === companyId && m[2] === threadId);
    } else {
      const m = decodedPath.match(/^\/messaging\/thread\/([^/?#]+)\/?$/);
      pageMatchesThread = Boolean(m && m[1] === threadId);
    }

    const scopeRoot = getScopeRoot();
    const composer = scopeRoot ? scopeRoot.querySelector(composerSelector) : null;
    const composerFound = Boolean(composer && isVisibleEl(composer));
    const composerDisabled = Boolean(
      composer && (composer.disabled || composer.getAttribute('aria-disabled') === 'true' || composer.getAttribute('contenteditable') === 'false')
    );
    const fileInputFound = Boolean(scopeRoot && scopeRoot.querySelector('input.msg-form__attachment-upload-input[type="file"]'));
    let hasSendButton = false;
    if (scopeRoot) {
      if (companyId) {
        hasSendButton = Array.from(scopeRoot.querySelectorAll('button.artdeco-button--primary')).some(
          (b) => /^send$/i.test(String(b.innerText || '').trim()) && isVisibleEl(b)
        );
      } else {
        const personalBtn = scopeRoot.querySelector('button.msg-form__send-button');
        hasSendButton = Boolean(personalBtn && isVisibleEl(personalBtn));
      }
    }

    const recipientEl = scopeRoot
      ? (scopeRoot.querySelector('#thread-detail-jump-target')
        || scopeRoot.querySelector('.org-inbox-thread__title-bar-title')
        || scopeRoot.querySelector('.org-inbox-thread__link-to-profile')
        || scopeRoot.querySelector('.msg-entity-lockup__entity-title')
        || scopeRoot.querySelector('.msg-thread__link-to-profile'))
      : null;
    const recipientName = recipientEl ? String(recipientEl.innerText || '').split(/\n+/)[0].trim() : '';

    let companyName = '';
    if (companyId) {
      const compEl = document.querySelector('.org-top-card-summary__title, .org-page-navigation__title, h1');
      if (compEl) {
        const candidate = String(compEl.innerText || '').split(/\n+/)[0].trim();
        if (candidate && candidate.toLowerCase() !== 'messaging' && candidate.toLowerCase() !== 'inbox') {
          companyName = candidate;
        }
      }
    }

    return {
      url: location.href,
      urlPathname: decodedPath,
      pageMatchesThread,
      composerFound,
      composerDisabled,
      hasSendButton,
      fileInputFound,
      recipientName,
      companyName
    };
    """#

    private static let linkedInDmSendReadbackDomJS: String = linkedInDomHelperJS + #"""
    const sentText = String((params && params.text) || '').trim();
    const companyId = String((params && params.companyId) || '').trim();
    const snippet = sentText.slice(0, 64).toLowerCase();

    let composerPresent = false;
    let composerCleared = false;
    let messageFound = false;
    let errorAlert = '';

    const composerSelector = companyId
      ? 'textarea.org-inbox-thread-footer__contenteditable'
      : '.msg-form__contenteditable[role="textbox"]';
    for (let attempt = 0; attempt < 8; attempt += 1) {
      messageFound = false;
      errorAlert = '';
      const scopeRoot = companyId
        ? document.querySelector('.org-inbox-thread__container')
        : document.querySelector('main');
      const composer = scopeRoot ? scopeRoot.querySelector(composerSelector) : null;
      composerPresent = Boolean(composer);
      const rawComposerText = composer
        ? (typeof composer.value === 'string' ? composer.value : String(composer.innerText || ''))
        : '';
      composerCleared = Boolean(composer && rawComposerText.replace(/\u00a0/g, ' ').trim().length === 0);

      const rawBodies = scopeRoot
        ? Array.from(scopeRoot.querySelectorAll(
          companyId
            ? '.msg-s-event-listitem__body, [class*="message"] p, [class*="event-listitem"] p'
            : 'li.msg-s-message-list__event .msg-s-event-listitem__body'
        )).filter((el) => !el.closest('footer, form, .msg-form__contenteditable, textarea, .org-inbox-thread__title-bar'))
        : [];
      const tail = rawBodies.slice(-8);
      for (let i = tail.length - 1; i >= 0; i -= 1) {
        const txt = String(tail[i].innerText || '').trim().toLowerCase();
        if (snippet && txt.includes(snippet)) {
          messageFound = true;
          break;
        }
      }

      errorAlert = findVisibleErrorAlert();
      if (errorAlert || (messageFound && (!composerPresent || composerCleared))) break;
      await new Promise((r) => setTimeout(r, 250));
    }

    return {
      url: location.href,
      messageFound,
      composerPresent,
      composerCleared,
      errorAlert
    };
    """#

    private static let linkedInDmSendModuleJS: String = linkedInAdminSharedJS + #"""
    export function transform(envelope) {
      if (!envelope) return { ok: false, reason: 'missing_envelope' };
      const params = envelope.params || {};
      const threadId = validateThreadId(params.threadId);
      const rawCompany = String(params.companyId || '').trim();
      const companyId = rawCompany ? validateCompanyId(rawCompany) : '';
      const mailbox = companyId ? ('company:' + companyId) : 'personal';

      if (envelope.mode === 'verify_preflight') {
        const text = String(params.text || '').trim();
        if (!text) {
          return { ok: false, reason: 'Direct message text must not be empty.' };
        }
        if (text.length > 8000) {
          return { ok: false, reason: 'Direct message text exceeds the 8,000-character limit.' };
        }
        if (!threadId) {
          return { ok: false, reason: 'Provide a valid threadId from linkedin.dm.inbox.read@1 (without urn:li: prefix).' };
        }
        if (rawCompany && !companyId) {
          return { ok: false, reason: 'companyId must be a numeric LinkedIn organization ID.' };
        }
        const dom = (envelope.payload && envelope.payload.dom) || {};
        let matches = dom.pageMatchesThread === true;
        if (typeof dom.urlPathname === 'string') {
          matches = matches && pathMatchesLinkedInThread(dom.urlPathname, threadId, companyId);
        }
        if (!matches) {
          return { ok: false, reason: 'Active LinkedIn tab does not match the requested threadId and mailbox.' };
        }
        if (dom.composerFound !== true || dom.composerDisabled === true) {
          return { ok: false, reason: 'LinkedIn message composer is not ready or is disabled in this thread.' };
        }
        const attachmentCount = Number((envelope.payload && envelope.payload.attachmentCount) || 0);
        if (attachmentCount > 0 && dom.fileInputFound !== true) {
          return { ok: false, reason: 'LinkedIn message attachment input is not available in this thread.' };
        }
        const recipient = String(dom.recipientName || threadId).trim();
        const companyLabel = String(dom.companyName || '').trim();
        const detail = companyId
          ? ('LinkedIn company inbox (' + (companyLabel || companyId) + ') DM to ' + recipient)
          : ('LinkedIn DM to ' + recipient);
        const mailboxScope = companyId ? 'company' : 'personal';
        const sendMode = dom.hasSendButton === true
          ? (companyId ? 'company_button' : 'personal_button')
          : (companyId ? 'company_enter' : 'personal_enter');
        return {
          ok: true,
          resolved: { threadId, mailbox, mailboxScope, sendMode },
          summaryDetail: detail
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
              reason: 'LinkedIn reported an error while positive send signals were also observed: ' + errorAlert
            };
          }
          return {
            status: 'absent',
            output: null,
            reason: 'LinkedIn rejected the direct message: ' + errorAlert
          };
        }
        if (confirmedMessage) {
          return {
            status: 'applied',
            output: {
              sent: true,
              threadId: threadId || String(params.threadId || ''),
              mailbox,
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
            : 'Could not verify whether the LinkedIn direct message was delivered.'
        };
      }

      return { ok: false, reason: 'unsupported_mode' };
    }
    """#

    // MARK: - LinkedIn Company List Extractor & Transform

    private static let linkedInCompanyListDomExtractorJS: String = linkedInDomHelperJS + #"""
    const links = Array.from(document.querySelectorAll('a[href*="/company/"]'));
    const byId = new Map();
    for (const a of links) {
      const href = String(a.getAttribute('href') || '');
      const m = href.match(/\/company\/([0-9]{1,20})\/admin/);
      if (!m || !m[1] || byId.has(m[1])) continue;
      byId.set(m[1], {
        companyId: m[1],
        name: String(a.innerText || '').split(/\n+/)[0].trim()
      });
    }
    return {
      url: location.href,
      items: Array.from(byId.values())
    };
    """#

    private static let linkedInCompanyListModuleJS: String = linkedInAdminSharedJS + #"""
    export function transform(envelope) {
      if (!envelope) return { ok: false, reason: 'missing_envelope' };
      const params = envelope.params || {};
      const parsedMax = Number(params.maxItems);
      const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) && parsedMax > 0 ? Math.floor(parsedMax) : 50, 50));
      const rawSlug = String(params.slug || '').trim();
      if (rawSlug && !/^[A-Za-z0-9_-]{1,100}$/.test(rawSlug)) {
        return { ok: false, reason: 'slug must contain only letters, numbers, hyphens, or underscores.' };
      }

      if (envelope.mode === 'build_fetch') {
        const path = rawSlug
          ? ('/voyager/api/organization/companies?q=universalName&universalName=' + encodeURIComponent(rawSlug))
          : ('/voyager/api/organization/companies?q=admin&count=' + maxItems);
        return {
          ok: true,
          path,
          method: 'GET',
          headers: {
            'accept': 'application/vnd.linkedin.normalized+json+2.1',
            'x-restli-protocol-version': '2.0.0'
          }
        };
      }

      if (envelope.mode === 'project_network') {
        const exchanges = Array.isArray(envelope.payload) ? envelope.payload : [];
        let sawValid = false;
        let sawExpectedElements = false;
        const byId = new Map();

        for (const ex of exchanges) {
          if (!ex || Number(ex.status) !== 200 || !ex.body || typeof ex.body !== 'object') continue;
          const body = ex.body;
          const included = Array.isArray(body.included) ? body.included : null;
          const starElements = body.data && Array.isArray(body.data['*elements']) ? body.data['*elements'] : null;
          const rawElements = Array.isArray(body.elements) ? body.elements : null;
          if (!included && !starElements && !rawElements) continue;
          sawValid = true;
          if ((starElements && starElements.length > 0) || (rawElements && rawElements.length > 0)) {
            sawExpectedElements = true;
          }
          const allowedUrns = starElements ? new Set(starElements.map((u) => String(u || ''))) : null;

          const followingByUrn = {};
          const followingById = {};
          for (const item of (included || [])) {
            if (!item || typeof item !== 'object') continue;
            const t = String(item.$type || '');
            if (t.includes('FollowingInfo')) {
              const urn = String(item.entityUrn || '');
              const count = toFiniteIntOrNull(item.followerCount);
              if (count !== null) {
                if (urn) followingByUrn[urn] = count;
                const idm = urn.match(/:([0-9]{1,20})$/);
                if (idm && idm[1]) followingById[idm[1]] = count;
              }
            }
          }

          const candidates = (included || []).concat(rawElements || []);
          for (const item of candidates) {
            if (!item || typeof item !== 'object') continue;
            const t = String(item.$type || '');
            const urn = String(item.entityUrn || '');
            if (!t.includes('organization.Company') && !/^urn:li:(?:fs_normalized_company|fsd_company|company):[0-9]+$/.test(urn)) {
              continue;
            }
            if (allowedUrns && !allowedUrns.has(urn)) {
              continue;
            }
            const idm = urn.match(/:([0-9]{1,20})$/);
            const companyId = idm && idm[1] ? idm[1] : '';
            if (!companyId || byId.has(companyId)) continue;
            const slug = String(item.universalName || '').trim();
            const name = String(item.name || slug || companyId).trim();
            const followRef = String(item['*followingInfo'] || '');
            const inlineFollowerCount = item.followingInfo ? toFiniteIntOrNull(item.followingInfo.followerCount) : null;
            const followerCount = (followRef && followingByUrn[followRef] !== undefined)
              ? followingByUrn[followRef]
              : (followingById[companyId] !== undefined ? followingById[companyId] : inlineFollowerCount);
            const staffCount = toFiniteIntOrNull(item.staffCount);
            byId.set(companyId, {
              companyId,
              slug,
              name,
              followerCount,
              staffCount,
              eligibleForInviteToFollow: typeof item.eligibleForInviteToFollow === 'boolean' ? item.eligibleForInviteToFollow : null,
              url: 'https://www.linkedin.com/company/' + encodeURIComponent(slug || companyId) + '/',
              adminUrl: 'https://www.linkedin.com/company/' + companyId + '/admin/dashboard/'
            });
          }
        }
        if (!sawValid || (sawExpectedElements && byId.size === 0)) {
          return { ok: false, reason: 'linkedin_company_list_schema_drift' };
        }
        const items = Array.from(byId.values()).slice(0, maxItems);
        return {
          ok: true,
          inspectedCount: items.length,
          output: { items }
        };
      }

      if (envelope.mode === 'project_dom') {
        if (rawSlug) {
          return { ok: false, reason: 'linkedin_company_slug_lookup_requires_voyager' };
        }
        const raw = envelope.payload || {};
        const rawItems = Array.isArray(raw.items) ? raw.items : [];
        const items = rawItems.slice(0, maxItems).map((it) => {
          const cid = validateCompanyId(it && it.companyId);
          return cid ? {
            companyId: cid,
            slug: '',
            name: String((it && it.name) || cid).trim(),
            followerCount: null,
            staffCount: null,
            eligibleForInviteToFollow: null,
            url: 'https://www.linkedin.com/company/' + cid + '/',
            adminUrl: 'https://www.linkedin.com/company/' + cid + '/admin/dashboard/'
          } : null;
        }).filter(Boolean);
        if (items.length === 0) {
          return { ok: false, reason: 'linkedin_company_list_dom_unavailable' };
        }
        return {
          ok: true,
          inspectedCount: items.length,
          output: { items }
        };
      }

      return { ok: false, reason: 'unsupported_mode' };
    }
    """#

    // MARK: - LinkedIn Company Followers Extractor & Transform

    private static let linkedInCompanyFollowersDomExtractorJS: String = linkedInDomHelperJS + #"""
    const companyId = String((params && params.companyId) || '').trim();
    const parsedMax = Number((params && params.maxItems) || 20);
    const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) ? Math.floor(parsedMax) : 20, 100));
    const followerType = String((params && params.followerType) || 'people').trim().toLowerCase();
    const rawClicks = (params && params.loadMoreClicks !== undefined && params.loadMoreClicks !== null && params.loadMoreClicks !== '')
      ? Number(params.loadMoreClicks)
      : 1;
    const loadMoreClicks = Math.max(0, Math.min(Number.isFinite(rawClicks) ? Math.floor(rawClicks) : 1, 10));

    const decodedPath = safeDecodePath();
    const pageMatchesCompany = matchesCompanyAdminPath(decodedPath, companyId, '/analytics/followers');

    const analyticsContainerFound = Boolean(
      document.querySelector('.org-view-page-followers-module__show-all-followers-btn, .org-followers-analytics-v2, [class*="org-analytics"]')
    );

    const headerEl = document.querySelector('.org-top-card-summary__title, .org-page-navigation__title, h1');
    const companyName = headerEl
      ? String(headerEl.innerText || '').split(/\n+/)[0].trim()
      : String(document.title || '').replace(/\s*\|\s*LinkedIn.*$/i, '').trim();

    let totalFollowers = null;
    let newFollowers = null;
    const bodyText = String((document.querySelector('main') || document.body).innerText || '');
    const totalMatch = bodyText.match(/([\d,]+)\s*\n?\s*Total followers/i);
    if (totalMatch && totalMatch[1]) {
      totalFollowers = parseInt(totalMatch[1].replace(/,/g, ''), 10);
    }
    const newMatch = bodyText.match(/([\d,]+)\s*\n?\s*New followers/i);
    if (newMatch && newMatch[1]) {
      newFollowers = parseInt(newMatch[1].replace(/,/g, ''), 10);
    }

    let modalFound = false;
    let requestedTabFound = followerType !== 'pages';
    const followers = [];
    if (pageMatchesCompany) {
      let modal = document.querySelector('.org-view-page-followers-modal');
      if (!modal || !isVisibleEl(modal)) {
        const trigger = document.querySelector('.org-view-page-followers-module__show-all-followers-btn')
          || Array.from(document.querySelectorAll('button')).find((b) => /show all followers/i.test(String(b.innerText || '')) && isVisibleEl(b));
        if (trigger) {
          trigger.click();
          for (let i = 0; i < 20; i += 1) {
            await new Promise((r) => setTimeout(r, 250));
            modal = document.querySelector('.org-view-page-followers-modal');
            if (modal && isVisibleEl(modal)) break;
          }
        }
      }
      if (modal && isVisibleEl(modal)) {
        modalFound = true;
        if (followerType === 'pages') {
          const pagesBtn = Array.from(modal.querySelectorAll('button')).find(
            (b) => /^pages$/i.test(String(b.innerText || '').trim()) && isVisibleEl(b)
          );
          if (pagesBtn) {
            requestedTabFound = true;
            pagesBtn.click();
            await new Promise((r) => setTimeout(r, 1000));
          } else {
            requestedTabFound = false;
          }
        }
        const rowSelector = '.org-view-page-followers-modal__follower-list-item, li.artdeco-list__item';
        for (let i = 0; i < 12; i += 1) {
          if (modal.querySelectorAll(rowSelector).length > 0) break;
          await new Promise((r) => setTimeout(r, 250));
        }
        for (let clickIdx = 0; clickIdx < loadMoreClicks; clickIdx += 1) {
          const currentCount = modal.querySelectorAll(rowSelector).length;
          if (currentCount >= maxItems) break;
          const moreBtn = Array.from(modal.querySelectorAll('button')).find(
            (b) => /show more results/i.test(String(b.innerText || '')) && !b.disabled && isVisibleEl(b)
          );
          if (!moreBtn) break;
          moreBtn.click();
          for (let w = 0; w < 12; w += 1) {
            await new Promise((r) => setTimeout(r, 250));
            if (modal.querySelectorAll(rowSelector).length > currentCount) break;
          }
        }

        const seenUrls = new Set();
        const rows = Array.from(modal.querySelectorAll(rowSelector));
        for (const row of rows) {
          const link = row.querySelector('a[href*="/in/"], a[href*="/company/"], a[href*="/school/"]');
          const href = link ? String(link.getAttribute('href') || '') : '';
          let profileUrl = '';
          if (href) {
            try { profileUrl = new URL(href, location.origin).href.split('?')[0]; } catch (_) {}
          }
          const lines = String(row.innerText || '')
            .split(/\n+/)
            .map((s) => s.trim())
            .filter(Boolean);
          if (lines.length === 0) continue;
          const dedupeKey = profileUrl || lines[0];
          if (seenUrls.has(dedupeKey)) continue;
          seenUrls.add(dedupeKey);

          const rawName = lines[0].replace(/\s*·\s*(1st|2nd|3rd\+?|3rd)\s*$/i, '').trim();
          let degree = '';
          const degInline = lines[0].match(/(1st|2nd|3rd\+?)/i);
          if (degInline) {
            degree = degInline[1];
          } else {
            const degLine = lines.find((l) => /^(?:·\s*)?(1st|2nd|3rd\+?)$/i.test(l));
            if (degLine) degree = degLine.replace(/^·\s*/, '');
          }
          const followedLine = lines.find((l) => /^(?:Followed|Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)/i.test(l) && /\b20\d{2}\b/.test(l)) || '';
          const headline = lines.slice(1).find((l) =>
            l !== followedLine
            && !/^(?:·\s*)?(1st|2nd|3rd\+?)$/i.test(l)
            && !/^View\s/i.test(l)
            && !/^\d+(?:st|nd|rd) degree connection$/i.test(l)
          ) || '';
          const hm = profileUrl.match(/\/(?:in|company|school)\/([^/?#]+)/i);
          followers.push({
            name: rawName,
            handle: hm && hm[1] ? hm[1] : '',
            profileUrl,
            connectionDegree: degree,
            headline,
            followedLabel: followedLine,
            entityType: followerType === 'pages' ? 'pages' : 'people'
          });
        }
      }
    }

    return {
      url: location.href,
      pageMatchesCompany,
      analyticsContainerFound,
      companyName,
      totalFollowers,
      newFollowers,
      modalFound,
      requestedTabFound,
      followers
    };
    """#

    private static let linkedInCompanyFollowersModuleJS: String = linkedInAdminSharedJS + #"""
    export function transform(envelope) {
      if (!envelope || envelope.mode !== 'project_dom') {
        return { ok: false, reason: 'unsupported_mode' };
      }
      const params = envelope.params || {};
      const companyId = validateCompanyId(params.companyId);
      if (!companyId) {
        return { ok: false, reason: 'companyId must be a numeric LinkedIn organization ID.' };
      }
      const followerType = String(params.followerType || 'people').trim().toLowerCase();
      if (!['people', 'pages'].includes(followerType)) {
        return { ok: false, reason: 'followerType must be people or pages.' };
      }
      const parsedMax = Number(params.maxItems);
      const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) && parsedMax > 0 ? Math.floor(parsedMax) : 20, 100));

      const raw = envelope.payload || {};
      if (raw.pageMatchesCompany !== true) {
        return { ok: false, reason: 'Active LinkedIn tab is not on the requested company page follower analytics view.' };
      }
      if (raw.analyticsContainerFound !== true) {
        return { ok: false, reason: 'LinkedIn follower analytics container was not found.' };
      }
      const totalFollowers = toFiniteIntOrNull(raw.totalFollowers);
      const newFollowers = toFiniteIntOrNull(raw.newFollowers);
      if (totalFollowers !== 0 && raw.modalFound !== true) {
        return { ok: false, reason: 'LinkedIn followers modal did not open.' };
      }
      if (raw.modalFound === true && raw.requestedTabFound === false) {
        return { ok: false, reason: 'Requested followerType tab (' + followerType + ') was not found in the followers modal.' };
      }
      const rawFollowers = Array.isArray(raw.followers) ? raw.followers : [];
      const followers = rawFollowers.slice(0, maxItems).map((f) => ({
        name: String((f && f.name) || '').trim(),
        handle: String((f && f.handle) || '').trim(),
        profileUrl: String((f && f.profileUrl) || '').trim(),
        connectionDegree: String((f && f.connectionDegree) || '').trim(),
        headline: String((f && f.headline) || '').trim(),
        followedLabel: String((f && f.followedLabel) || '').trim(),
        entityType: String((f && f.entityType) || followerType)
      })).filter((f) => f.name || f.profileUrl);

      return {
        ok: true,
        inspectedCount: followers.length,
        output: {
          companyId,
          companyName: String(raw.companyName || '').trim(),
          followerType,
          analytics: {
            totalFollowers,
            newFollowers
          },
          followers
        }
      };
    }
    """#

    // MARK: - LinkedIn Company Invitable Connections Extractor & Transform

    private static let linkedInCompanyInvitableDomExtractorJS: String = linkedInDomHelperJS + #"""
    const companyId = String((params && params.companyId) || '').trim();
    const query = String((params && params.query) || '').trim();
    const filterParam = String((params && params.filter) || 'connections').trim().toLowerCase();
    const parsedMax = Number((params && params.maxItems) || 25);
    const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) ? Math.floor(parsedMax) : 25, 100));
    const rawClicks = (params && params.loadMoreClicks !== undefined && params.loadMoreClicks !== null && params.loadMoreClicks !== '')
      ? Number(params.loadMoreClicks)
      : 1;
    const loadMoreClicks = Math.max(0, Math.min(Number.isFinite(rawClicks) ? Math.floor(rawClicks) : 1, 10));

    const decodedPath = safeDecodePath();
    const pageMatchesCompany = matchesCompanyAdminPath(decodedPath, companyId, '/analytics/followers');

    let modal = null;
    for (let i = 0; i < 20; i += 1) {
      modal = document.querySelector('.org-invite-to-follow-picker__modal');
      if (modal && isVisibleEl(modal)) break;
      await new Promise((r) => setTimeout(r, 250));
    }
    const modalFound = Boolean(modal && isVisibleEl(modal));

    let companyName = '';
    const pageTitleEl = document.querySelector('.org-top-card-summary__title, .org-page-navigation__title');
    if (pageTitleEl) companyName = String(pageTitleEl.innerText || '').split(/\n+/)[0].trim();

    let creditsAvailable = null;
    let creditsTotal = null;
    let creditRefillDate = '';
    let filterApplied = filterParam !== 'similar_pages';
    let searchInputFound = !query;
    const items = [];

    if (pageMatchesCompany && modalFound) {
      if (filterParam === 'similar_pages') {
        const pill = Array.from(modal.querySelectorAll('button')).find(
          (b) => /followers of similar pages/i.test(String(b.innerText || '')) && isVisibleEl(b)
        );
        if (pill) {
          filterApplied = true;
          pill.click();
          await new Promise((r) => setTimeout(r, 900));
        } else {
          filterApplied = false;
        }
      }
      if (query) {
        const searchInput = modal.querySelector('input[placeholder="Search connections by name"], input[aria-label*="Search connections" i]');
        if (searchInput) {
          searchInputFound = true;
          setReactOrEmberInput(searchInput, query);
          await new Promise((r) => setTimeout(r, 1000));
        } else {
          searchInputFound = false;
        }
      }
      for (let i = 0; i < 12; i += 1) {
        if (modal.querySelectorAll('li.artdeco-typeahead__result, input[id^="invitee-picker-connection-item-"]').length > 0) break;
        await new Promise((r) => setTimeout(r, 250));
      }
      for (let clickIdx = 0; clickIdx < loadMoreClicks; clickIdx += 1) {
        const currentCount = modal.querySelectorAll('input[id^="invitee-picker-connection-item-"]').length;
        if (currentCount >= maxItems) break;
        const moreBtn = Array.from(modal.querySelectorAll('button')).find(
          (b) => /show more results/i.test(String(b.innerText || '')) && !b.disabled && isVisibleEl(b)
        );
        if (!moreBtn) break;
        moreBtn.click();
        for (let w = 0; w < 12; w += 1) {
          await new Promise((r) => setTimeout(r, 250));
          if (modal.querySelectorAll('input[id^="invitee-picker-connection-item-"]').length > currentCount) break;
        }
      }

      const modalText = String(modal.innerText || '');
      const creditMatch = modalText.match(/(\d+)\s*\/\s*(\d+)\s*credits available/i);
      if (creditMatch) {
        creditsAvailable = parseInt(creditMatch[1], 10);
        creditsTotal = parseInt(creditMatch[2], 10);
      }
      const refillMatch = modalText.match(/Credit refill:\s*([^\n·]+)/i);
      if (refillMatch && refillMatch[1]) {
        creditRefillDate = refillMatch[1].trim();
      }
      if (!companyName) {
        const hMatch = modalText.match(/Invite connections to follow\s+([^\n]+)/i);
        if (hMatch && hMatch[1]) companyName = hMatch[1].trim();
      }

      const checkboxes = Array.from(modal.querySelectorAll('input[id^="invitee-picker-connection-item-"][id$="-checkbox-right"]'));
      const seen = new Set();
      for (const cb of checkboxes) {
        const checkboxId = String(cb.id || '');
        const m = checkboxId.match(/^invitee-picker-connection-item-([A-Za-z0-9_-]+)-checkbox-right$/);
        if (!m || !m[1] || seen.has(m[1])) continue;
        seen.add(m[1]);
        const row = cb.closest('li') || cb.parentElement;
        const lines = row
          ? String(row.innerText || '').split(/\n+/).map((s) => s.trim()).filter(Boolean)
          : [];
        const name = lines[0] || '';
        const statusLine = lines.find((l) => /^(Following|Invited|Pending|Already invited)$/i.test(l)) || '';
        const headline = lines.slice(1).find((l) => l !== statusLine) || '';
        items.push({
          profileId: m[1],
          checkboxId,
          name,
          headline,
          eligible: !cb.disabled,
          checked: Boolean(cb.checked),
          statusLabel: statusLine
        });
      }
    }

    return {
      url: location.href,
      pageMatchesCompany,
      modalFound,
      companyName,
      creditsAvailable,
      creditsTotal,
      creditRefillDate,
      filterApplied,
      searchInputFound,
      items
    };
    """#

    private static let linkedInCompanyInvitableModuleJS: String = linkedInAdminSharedJS + #"""
    export function transform(envelope) {
      if (!envelope || envelope.mode !== 'project_dom') {
        return { ok: false, reason: 'unsupported_mode' };
      }
      const params = envelope.params || {};
      const companyId = validateCompanyId(params.companyId);
      if (!companyId) {
        return { ok: false, reason: 'companyId must be a numeric LinkedIn organization ID.' };
      }
      const filterParam = String(params.filter || 'connections').trim().toLowerCase();
      if (!['connections', 'similar_pages'].includes(filterParam)) {
        return { ok: false, reason: 'filter must be connections or similar_pages.' };
      }
      const parsedMax = Number(params.maxItems);
      const maxItems = Math.max(1, Math.min(Number.isFinite(parsedMax) && parsedMax > 0 ? Math.floor(parsedMax) : 25, 100));

      const raw = envelope.payload || {};
      if (raw.pageMatchesCompany !== true) {
        return { ok: false, reason: 'Active LinkedIn tab is not on the requested company page follower analytics view.' };
      }
      if (raw.modalFound !== true) {
        return { ok: false, reason: 'LinkedIn invite-to-follow dialog did not open for this company page.' };
      }
      if (raw.filterApplied === false) {
        return { ok: false, reason: 'Requested invite filter (' + filterParam + ') was not found in the invite dialog.' };
      }
      if (raw.searchInputFound === false) {
        return { ok: false, reason: 'Invite dialog search input was not found for query filtering.' };
      }
      const rawItems = Array.isArray(raw.items) ? raw.items : [];
      const items = rawItems.slice(0, maxItems).map((it) => ({
        profileId: String((it && it.profileId) || '').trim(),
        checkboxId: String((it && it.checkboxId) || '').trim(),
        name: String((it && it.name) || '').trim(),
        headline: String((it && it.headline) || '').trim(),
        eligible: Boolean(it && it.eligible),
        checked: Boolean(it && it.checked),
        statusLabel: String((it && it.statusLabel) || '').trim()
      })).filter((it) => it.profileId);

      return {
        ok: true,
        inspectedCount: items.length,
        output: {
          companyId,
          companyName: String(raw.companyName || '').trim(),
          filter: filterParam,
          creditsAvailable: toFiniteIntOrNull(raw.creditsAvailable),
          creditsTotal: toFiniteIntOrNull(raw.creditsTotal),
          creditRefillDate: String(raw.creditRefillDate || '').trim(),
          items
        }
      };
    }
    """#

    // MARK: - LinkedIn Company Invite Followers Preflight, Readback & Transform

    private static let linkedInCompanyInvitePreflightDomJS: String = linkedInDomHelperJS + #"""
    const companyId = String((params && params.companyId) || '').trim();
    const rawIds = String((params && params.profileIds) || '')
      .split(',')
      .map((s) => s.trim())
      .filter(Boolean);
    const query = String((params && params.query) || '').trim();

    const decodedPath = safeDecodePath();
    const pageMatchesCompany = matchesCompanyAdminPath(decodedPath, companyId, '/analytics/followers');

    let modal = null;
    for (let i = 0; i < 20; i += 1) {
      modal = document.querySelector('.org-invite-to-follow-picker__modal');
      if (modal && isVisibleEl(modal)) break;
      await new Promise((r) => setTimeout(r, 250));
    }
    const modalFound = Boolean(modal && isVisibleEl(modal));

    let companyName = '';
    const pageTitleEl = document.querySelector('.org-top-card-summary__title, .org-page-navigation__title');
    if (pageTitleEl) companyName = String(pageTitleEl.innerText || '').split(/\n+/)[0].trim();

    let creditsAvailable = null;
    let creditsTotal = null;
    let preselectedCount = 0;
    const targets = [];

    if (pageMatchesCompany && modalFound) {
      if (query) {
        const searchInput = modal.querySelector('input[placeholder="Search connections by name"], input[aria-label*="Search connections" i]');
        if (searchInput && searchInput.value !== query) {
          setReactOrEmberInput(searchInput, query);
          await new Promise((r) => setTimeout(r, 1000));
        }
      }
      for (let i = 0; i < 12; i += 1) {
        if (modal.querySelectorAll('input[id^="invitee-picker-connection-item-"]').length > 0) break;
        await new Promise((r) => setTimeout(r, 250));
      }

      const modalText = String(modal.innerText || '');
      const creditMatch = modalText.match(/(\d+)\s*\/\s*(\d+)\s*credits available/i);
      if (creditMatch) {
        creditsAvailable = parseInt(creditMatch[1], 10);
        creditsTotal = parseInt(creditMatch[2], 10);
      }
      if (!companyName) {
        const hMatch = modalText.match(/Invite connections to follow\s+([^\n]+)/i);
        if (hMatch && hMatch[1]) companyName = hMatch[1].trim();
      }

      preselectedCount = modal.querySelectorAll('input[id^="invitee-picker-connection-item-"]:checked').length;

      const seen = new Set();
      for (const pid of rawIds) {
        if (seen.has(pid) || !/^[A-Za-z0-9_-]{4,128}$/.test(pid)) continue;
        seen.add(pid);
        const cbId = 'invitee-picker-connection-item-' + pid + '-checkbox-right';
        const cb = document.getElementById(cbId);
        const inModal = Boolean(cb && modal.contains(cb));
        const row = inModal ? (cb.closest('li') || cb.parentElement) : null;
        const visible = Boolean(row && isVisibleEl(row));
        const name = row ? (String(row.innerText || '').split(/\n+/).map((s) => s.trim()).filter(Boolean)[0] || '') : '';
        targets.push({
          profileId: pid,
          found: inModal,
          visible,
          disabled: Boolean(inModal && (cb.disabled || cb.getAttribute('aria-disabled') === 'true')),
          checked: Boolean(inModal && cb.checked),
          name
        });
      }
    }

    return {
      url: location.href,
      pageMatchesCompany,
      modalFound,
      companyName,
      creditsAvailable,
      creditsTotal,
      preselectedCount,
      targets
    };
    """#

    private static let linkedInCompanyInviteReadbackDomJS: String = linkedInDomHelperJS + #"""
    let modalClosed = false;
    let successToast = false;
    let errorAlert = '';

    for (let attempt = 0; attempt < 8; attempt += 1) {
      modalClosed = false;
      successToast = false;
      errorAlert = '';
      const modal = document.querySelector('.org-invite-to-follow-picker__modal');
      modalClosed = !modal || !isVisibleEl(modal);

      const toasts = Array.from(document.querySelectorAll('.artdeco-toast-item, [role="status"]')).filter(isVisibleEl);
      for (const t of toasts) {
        const txt = String(t.innerText || '').trim();
        if (/(invitation|invited|sent)/i.test(txt) && !/(error|fail|could not|unable)/i.test(txt)) {
          successToast = true;
          break;
        }
      }
      errorAlert = findVisibleErrorAlert();
      if (errorAlert || modalClosed || successToast) break;
      await new Promise((r) => setTimeout(r, 250));
    }

    return {
      url: location.href,
      modalClosed,
      successToast,
      errorAlert
    };
    """#

    private static let linkedInCompanyInviteModuleJS: String = linkedInAdminSharedJS + #"""
    function parseProfileIds(raw) {
      const tokens = String(raw || '').split(',').map((s) => s.trim());
      if (tokens.length === 0 || tokens.length > 25) return { ok: false, reason: 'profileIds must provide between 1 and 25 comma-separated IDs.' };
      const seen = new Set();
      const out = [];
      for (const tok of tokens) {
        if (!/^[A-Za-z0-9_-]{4,128}$/.test(tok)) {
          return { ok: false, reason: 'Invalid profileId "' + tok + '". Use profileId values from linkedin.company.invitable.read@1.' };
        }
        if (!seen.has(tok)) {
          seen.add(tok);
          out.push(tok);
        }
      }
      if (out.length === 0 || out.length > 25) {
        return { ok: false, reason: 'profileIds must provide between 1 and 25 unique IDs.' };
      }
      return { ok: true, ids: out };
    }

    export function transform(envelope) {
      if (!envelope) return { ok: false, reason: 'missing_envelope' };
      const params = envelope.params || {};
      const companyId = validateCompanyId(params.companyId);
      const parsedIds = parseProfileIds(params.profileIds);

      if (envelope.mode === 'verify_preflight') {
        if (!companyId) {
          return { ok: false, reason: 'companyId must be a numeric LinkedIn organization ID.' };
        }
        if (!parsedIds.ok) {
          return { ok: false, reason: parsedIds.reason };
        }
        const ids = parsedIds.ids;
        const dom = (envelope.payload && envelope.payload.dom) || {};
        if (dom.pageMatchesCompany !== true) {
          return { ok: false, reason: 'Active LinkedIn tab is not on the requested company page follower analytics view.' };
        }
        if (dom.modalFound !== true) {
          return { ok: false, reason: 'LinkedIn invite-to-follow dialog did not open for this company page.' };
        }
        const creditsAvail = toFiniteIntOrNull(dom.creditsAvailable);
        const creditsTotal = toFiniteIntOrNull(dom.creditsTotal);
        if (creditsAvail === null || creditsAvail < 0) {
          return { ok: false, reason: 'Could not verify remaining LinkedIn invite credits before sending.' };
        }
        if (creditsAvail < ids.length) {
          return { ok: false, reason: 'Insufficient LinkedIn invite credits (' + creditsAvail + ' available, ' + ids.length + ' requested).' };
        }
        const preselectedCount = toFiniteIntOrNull(dom.preselectedCount);
        if (preselectedCount !== null && preselectedCount > 0) {
          return { ok: false, reason: 'Clear already-selected connections in the invite dialog before preparing linkedin.company.invite_followers@1.' };
        }

        const domTargets = Array.isArray(dom.targets) ? dom.targets : [];
        const byId = {};
        for (const t of domTargets) {
          if (t && typeof t.profileId === 'string') byId[t.profileId] = t;
        }
        const names = [];
        for (const pid of ids) {
          const t = byId[pid];
          if (!t || t.found !== true || t.visible !== true) {
            return { ok: false, reason: 'Connection ' + pid + ' is not visible in the invite dialog. Pass query or verify with linkedin.company.invitable.read@1.' };
          }
          if (t.disabled === true) {
            return { ok: false, reason: 'Connection ' + pid + ' is already following or already invited (checkbox disabled).' };
          }
          if (t.checked === true) {
            return { ok: false, reason: 'Connection ' + pid + ' is already checked in the invite dialog.' };
          }
          names.push(String(t.name || pid).trim());
        }
        const companyLabel = String(dom.companyName || ('company ' + companyId)).trim();
        const remaining = creditsAvail - ids.length;
        const creditSummary = creditsTotal !== null && creditsTotal > 0
          ? (creditsAvail + ' -> ' + remaining + '/' + creditsTotal + ' credits')
          : (creditsAvail + ' -> ' + remaining + ' credits');
        const namesPreview = names.length <= 3 ? names.join(', ') : (names.slice(0, 3).join(', ') + ' +' + (names.length - 3) + ' more');
        const noun = ids.length === 1 ? 'connection' : 'connections';
        return {
          ok: true,
          resolved: {
            companyId,
            normalizedProfileIds: ids.join(',')
          },
          summaryDetail: 'Invite ' + ids.length + ' ' + noun + ' (' + namesPreview + ') to follow ' + companyLabel + ' (' + creditSummary + ')'
        };
      }

      if (envelope.mode === 'verify_readback') {
        const dom = (envelope.payload && (envelope.payload.domReadback || envelope.payload.dom)) || envelope.payload || {};
        const errorAlert = String(dom.errorAlert || '').trim();
        const modalClosed = dom.modalClosed === true;
        const successToast = dom.successToast === true;
        const positive = modalClosed || successToast;

        if (errorAlert) {
          if (positive) {
            return {
              status: 'unknown',
              output: null,
              reason: 'LinkedIn reported an error while positive invite signals were also observed: ' + errorAlert
            };
          }
          return {
            status: 'absent',
            output: null,
            reason: 'LinkedIn rejected the follow invitation: ' + errorAlert
          };
        }
        if (modalClosed || successToast) {
          return {
            status: 'applied',
            output: {
              invited: true,
              companyId: companyId || String(params.companyId || ''),
              invitedCount: parsedIds.ok ? parsedIds.ids.length : 0
            }
          };
        }
        return {
          status: 'unknown',
          output: null,
          reason: 'Invite dialog remained open without confirmation toast.'
        };
      }

      return { ok: false, reason: 'unsupported_mode' };
    }
    """#

    // MARK: - LinkedIn Company Post Create Preflight, Readback & Transform

    private static let linkedInCompanyPostPreflightDomJS: String = linkedInDomHelperJS + #"""
    const companyId = String((params && params.companyId) || '').trim();
    const validCompanyId = /^[0-9]{1,20}$/.test(companyId);
    const findCompanyTrigger = () => {
      if (!validCompanyId) return null;
      const prefix = '/company/' + companyId + '/admin';
      return Array.from(document.querySelectorAll("a[href*='share=true']")).find((a) => {
        const href = String(a.getAttribute('href') || '');
        return href.includes(prefix) && isVisibleEl(a);
      }) || null;
    };
    for (let i = 0; i < 16; i += 1) {
      if (findCompanyTrigger() || document.querySelector('.share-box-v2__modal')) break;
      await new Promise((r) => setTimeout(r, 250));
    }

    const decodedPath = safeDecodePath();
    const pageMatchesCompany = matchesCompanyAdminPath(decodedPath, companyId, '');
    const trigger = findCompanyTrigger();
    const modalEl = document.querySelector('.share-box-v2__modal');
    const modalAlreadyOpen = Boolean(modalEl && isVisibleEl(modalEl));
    const shareTriggerFound = Boolean(trigger);

    const headerEl = document.querySelector('.org-top-card-summary__title, .org-page-navigation__title, h1');
    const companyName = headerEl
      ? String(headerEl.innerText || '').split(/\n+/)[0].trim()
      : String(document.title || '').replace(/\s*\|\s*LinkedIn.*$/i, '').trim();

    return {
      url: location.href,
      pageMatchesCompany,
      modalAlreadyOpen,
      shareTriggerFound,
      companyName
    };
    """#

    private static let linkedInCompanyPostReadbackDomJS: String = linkedInDomHelperJS + #"""
    let modalClosed = false;
    let successToast = false;
    let postUrl = '';
    let errorAlert = '';

    for (let attempt = 0; attempt < 8; attempt += 1) {
      modalClosed = false;
      successToast = false;
      postUrl = '';
      errorAlert = '';
      const modal = document.querySelector('.share-box-v2__modal');
      modalClosed = !modal || !isVisibleEl(modal);

      const toasts = Array.from(document.querySelectorAll('.artdeco-toast-item, [role="status"]')).filter(isVisibleEl);
      for (const t of toasts) {
        const txt = String(t.innerText || '').trim();
        if (/(post successful|view post|posted)/i.test(txt) && !/(error|fail|could not|unable)/i.test(txt)) {
          successToast = true;
          const link = t.querySelector('a[href*="/feed/update/"], a[href*="/posts/"]');
          if (link) {
            try { postUrl = new URL(link.getAttribute('href'), location.origin).href; } catch (_) {}
          }
          break;
        }
      }
      errorAlert = findVisibleErrorAlert();
      if (errorAlert || modalClosed || successToast) break;
      await new Promise((r) => setTimeout(r, 250));
    }

    return {
      url: location.href,
      modalClosed,
      successToast,
      postUrl,
      errorAlert
    };
    """#

    private static let linkedInCompanyPostModuleJS: String = linkedInAdminSharedJS + #"""
    export function transform(envelope) {
      if (!envelope) return { ok: false, reason: 'missing_envelope' };
      const params = envelope.params || {};
      const companyId = validateCompanyId(params.companyId);

      if (envelope.mode === 'verify_preflight') {
        if (!companyId) {
          return { ok: false, reason: 'companyId must be a numeric LinkedIn organization ID.' };
        }
        const text = String(params.text || '').trim();
        if (!text) {
          return { ok: false, reason: 'Company post text must not be empty.' };
        }
        if (text.length > 3000) {
          return { ok: false, reason: 'Company post text exceeds the 3,000-character limit.' };
        }
        const dom = (envelope.payload && envelope.payload.dom) || {};
        if (dom.pageMatchesCompany !== true) {
          return { ok: false, reason: 'Active LinkedIn tab is not on the requested company page admin dashboard.' };
        }
        if (dom.modalAlreadyOpen === true) {
          return { ok: false, reason: 'Close the open LinkedIn post composer before running linkedin.company.post.create@1 so the company page actor can be verified.' };
        }
        if (dom.shareTriggerFound !== true) {
          return { ok: false, reason: 'Company page post composer trigger was not found on the admin dashboard.' };
        }
        const companyLabel = String(dom.companyName || ('company ' + companyId)).trim();
        return {
          ok: true,
          resolved: { companyId },
          summaryDetail: 'Publish company post as ' + companyLabel + ' (company ' + companyId + ')'
        };
      }

      if (envelope.mode === 'verify_readback') {
        const dom = (envelope.payload && (envelope.payload.domReadback || envelope.payload.dom)) || envelope.payload || {};
        const errorAlert = String(dom.errorAlert || '').trim();
        const modalClosed = dom.modalClosed === true;
        const successToast = dom.successToast === true;
        const positive = modalClosed || successToast;

        if (errorAlert) {
          if (positive) {
            return {
              status: 'unknown',
              output: null,
              reason: 'LinkedIn reported an error while positive post signals were also observed: ' + errorAlert
            };
          }
          return {
            status: 'absent',
            output: null,
            reason: 'LinkedIn rejected the company post: ' + errorAlert
          };
        }
        if (modalClosed || successToast) {
          return {
            status: 'applied',
            output: {
              posted: true,
              companyId: companyId || String(params.companyId || ''),
              postUrl: String(dom.postUrl || '')
            }
          };
        }
        return {
          status: 'unknown',
          output: null,
          reason: 'Company post composer remained open without confirmation toast.'
        };
      }

      return { ok: false, reason: 'unsupported_mode' };
    }
    """#
}
