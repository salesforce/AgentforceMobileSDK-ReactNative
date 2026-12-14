# Service Agent conversation lifecycle validation

Run these checks against the installed bridge and its native SDK dependencies on
iOS 18 and a current iOS runtime, with a configured guest Service Agent. Native
SDK mock tests do not exercise Messaging storage or delivery acknowledgements.

1. Launch, exchange a message, dismiss, and launch again. Verify the transcript
   and session ID are retained and messages still work.
2. End Chat using the native menu, dismiss, and launch again. Verify the ended
   transcript remains visible without repeated dismissal. Send a message and
   verify reactivation succeeds.
3. After End Chat, call `startNewConversation()` directly. Verify a clean
   transcript, a different session ID, and a successful message/response exchange.
4. Call `startNewConversation()` while a chat is active and visible. Verify only
   one chat UI remains and the replacement receives messages. Repeat at least ten
   times, including immediately after a response and with acknowledgements pending.
5. Submit two start-new calls concurrently, then overlap start-new with launch,
   configure, dismiss, close, and settings reset. Verify the overlapping operation
   rejects, the first operation completes, and a later call can succeed.
6. Retest with custom appearance, feature flags, voice settings, view/UI/logging
   delegates, and hidden prechat fields. Verify applied settings and registrations
   survive a fresh Service Agent conversation.
7. Interrupt ending the outgoing session (for example, by going offline). Verify
   failures reach the caller instead of returning success for a replacement that
   was never presented. Retry after connectivity returns.
8. Monitor memory and live native client instances through repeated replacements.
   Verify superseded clients are released and callbacks from an outgoing chat do
   not dismiss the new chat. Repeat after a React Native reload.
9. While chat remains visible, await `resetSettings()`, then tap its close button.
   Verify the old chat dismisses. Configure and launch again, reconfigure while
   chat is visible, and verify its close button still works. Relaunch the same
   conversation and verify callbacks from the previous presentation cannot close
   the newly presented controller.

Capture session IDs from `onAgentResponse` events for comparison; session
initialization may complete after the launch promise resolves. Keep captured
conversation data local. Confirm logs contain no storage-destruction calls during
Service Agent start-new operations. Test explicit close/storage clearing separately.

Employee Agent and Android should retain their existing start-new behavior.
