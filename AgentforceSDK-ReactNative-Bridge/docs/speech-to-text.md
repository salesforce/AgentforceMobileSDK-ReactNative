# Customer STT preview for native SDK 264.2.0

This branch exposes the generic speech-to-text (STT) provider interface for customer
integration testing against the **published iOS and Android SDKs 264.2.0**. Consume
the bridge directly from this branch and add your implementation on top. Register
providers before JavaScript configures the SDK.

**This is an experimental preview. Real-provider end-to-end validation is pending.**
Native composer behavior still comes from 264.2.0; this branch does not supply or
simulate newer native SDK fixes. The provider owns permissions, audio capture,
recognition/service calls, and any storage or uploads. No recording implementation
or JavaScript transcript-injection API is included.

## What is enabled

- Native provider registration for Service and Employee Agents.
- JSON-only selection through `speechToText: { providerId, options }`.
- An explicit iOS customer-preview exception for the missing composer snapshot marker.
- The existing synchronous provider lifecycle, guarded bridge callbacks, and disposal.
- Android dictation is enabled only when a provider is configured. Real-time Agentforce
  Voice and its `enableVoice` setting are independent.

**Async finalization is disabled on both platforms**, even if a different native SDK
is supplied. Registering an `AsyncSpeechToTextProvider` rejects with `STT_UNAVAILABLE`
before replacing the current client/provider. Use `SpeechToTextProvider` for this
preview. Results arriving after synchronous Stop returns are discarded.

The iOS `getSpeechToTextContractVersion()` response is `1` so the JavaScript provider
configuration can be exercised. In this preview it describes the bridge API only;
it does **not** assert native snapshot/finalization support. The module explicitly
uses `SpeechToTextContract.customerPreview`; the default contract still requires the
native snapshot marker. This exception is specific to this branch and SDK 264.2.0.

## Configure from JavaScript

```typescript
import { AgentforceService } from '@salesforce/react-native-agentforce';

await AgentforceService.configure({
  type: 'service',
  serviceApiURL: 'https://example.my.salesforce-scrt.com',
  organizationId: 'your-org-id',
  esDeveloperName: 'your-deployment',
  speechToText: {
    providerId: 'customer.stt',
    options: { locale: 'en-US' },
  },
});
```

Use the same `speechToText` property with `type: 'employee'` and your normal Employee
configuration. Options must be a finite JSON object; keep credentials in native
secure storage. Omitting `speechToText` removes the binding and disables composer
dictation. The legacy configuration shape without an explicit agent type does not
support provider selection.

## Register on iOS

Import `ReactNativeAgentforce` with CocoaPods (`ReactNativeAgentforceSwift` with
SwiftPM). Register on MainActor during app startup:

```swift
try SpeechToTextProviders.shared.register(
    providerId: "customer.stt",
    factory: CustomerSpeechFactory()
)
```

Implement `SpeechToTextProviderFactory.makeProvider(options:)` to return a fresh,
inactive provider. The provider exposes your `AgentforceSpeechTranscriber` through
`speechRecognizer` and implements idempotent `dispose()`.

See the [iOS adapter example](../examples/ios/AppSpeechToTextProvider.swift). Supply
your own engine factory; the example does not record audio. Declare
`NSMicrophoneUsageDescription`, and `NSSpeechRecognitionUsageDescription` if using
Apple Speech. The engine checks permissions and releases its audio session.

For each start, capture that attempt's delegate. Publish full transcript snapshots
on MainActor while listening, and complete startup exactly once. Avoid reading a
newly assigned `self.delegate` from an old recognition callback. Stop may deliver
the final full snapshot synchronously before returning, including when the engine
reports idle first; **the older SDK's draft rendering can still lose that snapshot**.
Callbacks after Stop must not start capture, reactivate listening, or update a draft.

## Register on Android

Register on the main thread during app startup:

```kotlin
SpeechToTextProviders.register("customer.stt") { options ->
    CustomerSpeechProvider(options)
}
```

Implement `SpeechToTextProvider` with a `voiceManaging: AgentforceVoiceManaging` and
idempotent `dispose()`. See the [Android adapter example](../examples/android/AppSpeechToTextProvider.kt).
Supply your own engine, permission handling, and recognition implementation. Declare
`<uses-permission android:name="android.permission.RECORD_AUDIO" />` in the host
app manifest and request microphone permission at runtime.

The engine publishes full snapshots through `requestVoiceInput(updateResults,
endSpeech)` callbacks on the main thread. `stopVoiceInput()` must be safe before
`requestVoiceInput()` has run, including while permission/model checks are pending.
Invalidate startup work and old callbacks before releasing resources. A synchronous
Stop may publish its final snapshot before it returns. A cloud engine can use the
availability callback without requiring an on-device recognition model, but must
still check and obtain microphone permission.

## Binding and cleanup

Provider factories must not start capture. The bridge stages a replacement provider
before releasing the old binding/client, so a factory failure or unsupported async
provider preserves the current binding. Employee reconfiguration with the same
identity, creation settings, and provider/options reuses its client; token rotation
updates credentials. Changed provider/options require a new binding.

Dismiss the conversation before changing the selected provider/options. Dismissal
and close stop bridge capture; reset/unload disposes the binding. To unregister,
dismiss, configure without `speechToText`, then call the native registry's
`unregister` method. A leased provider cannot be unregistered. Providers must
invalidate outstanding recognition work and callbacks on disposal.

Configuration errors use `STT_INVALID_CONFIGURATION`, `STT_UNKNOWN_PROVIDER`,
`STT_PROVIDER_IN_USE`, or `STT_UNAVAILABLE`.

## Known native SDK 264.2.0 limitations

| Area | Preview limitation |
| --- | --- |
| iOS final draft | Ending dictation in the same MainActor turn as the final snapshot may drop the last update. Identical consecutive utterances can also expose the old composer observer behavior. |
| Results after Stop | No supported delayed final transcript after capture ends. Async finish/cancel, processing/Cancel UI, configurable finalization timeout, and its error UI require newer native SDKs and are disabled here. |
| Editing | New native cancellation rules for typing during startup/capture are absent. Later engine text can overwrite manual edits if the older composer does not stop the attempt. |
| Conversation changes and sends | New native attempt ownership and cancellation around conversation switches, Clear Chat, recommendations/welcome actions, and send are absent. Bridge guards help when the bridge receives a stop/dispose event; they cannot add missing SDK-owned events. |
| Native lifecycle | Older SDK startup, focus, background, and dismissal behavior remains in effect. The iOS bridge handles background/interruption notifications, but that does not replace all newer native lifecycle protections. |
| Stop controls | Existing 264.2.0 dictation controls remain in use. The newer async processing controls are not part of this preview. |

Start provider development in a single conversation. Distinguish provider defects
from these native composer limitations when reporting results. Do not work around
missing SDK behavior with private ViewModel access, fake capability marker classes,
or delayed listening-state manipulation in this generic bridge.

## Validation before customer use

Reinstall pods after switching branches so new bridge source files are included;
use the repository's existing app install/build commands. Keep CocoaPods/SwiftPM
and Gradle native dependency pins at 264.2.0.

- Register a provider and configure each agent type; verify the selected engine is used.
- Exercise permission denial, delayed startup, live full snapshots, synchronous Stop,
  and a fresh attempt. Report any final-draft loss separately from callback delivery.
- Verify callbacks from a stopped/disposed attempt do not affect a fresh attempt.
- Verify configuring without a provider hides dictation; real-time Voice is independent.
- Verify an async provider rejects and leaves the previous binding intact.
- Record actual 264.2.0 device behavior for edits, repeated utterances, conversation
  changes, close/background, and interruption. **Real-provider device E2E is pending.**

## Migrating off this preview

After upgrading to supported native SDK releases and the regular bridge, remove the
iOS customer-preview exception and restore marker-based capability detection. Keep
provider registration and the `speechToText` configuration. Async finalization needs
an explicit later opt-in after the native APIs and SDK composer lifecycle are available.
