# Agentforce React Native Bridge

> **Customer STT preview — SDK 264.2.0.** This branch relaxes the iOS snapshot
> capability check for provider integration testing. Async finalization is disabled
> on both platforms. Native composer limitations and pending real-provider E2E
> validation are documented in the [STT preview guide](docs/speech-to-text.md).

This directory contains the Agentforce bridge module: JavaScript API layer, sample app, and native iOS/Android code. Salesforce Mobile SDK is optional when the host supplies Employee Agent credentials directly.

## Installation

Install the package from npm:

```sh
npm install @salesforce/react-native-agentforce
```

The native module autolinks via the shipped `ReactNativeAgentforce` podspec (iOS) and Gradle library (Android). The npm package name is `@salesforce/react-native-agentforce`; the native module names (`ReactNativeAgentforce` pod, `react-native-agentforce` Gradle module) are unchanged.

### iOS (CocoaPods)

In your app’s `Podfile`:

```ruby
pod 'ReactNativeAgentforce', :path => '../node_modules/@salesforce/react-native-agentforce/ios'
```

Your app must also include the Agentforce iOS SDK in the Podfile so the bridge can link. For Mobile SDK sourced Employee Agent credentials, include Salesforce Mobile SDK and perform bootconfig + SDK initialization.

### iOS (SwiftPM experimental)

The npm package also ships `ios/Package.swift` for React Native's experimental
SwiftPM integration (introduced in React Native 0.87). The manifest uses the
Agentforce iOS `264.2.0` release, which selects its SwiftPM-specific SDK,
Service, and Voice XCFrameworks. Set the consuming app's iOS deployment target
to 17 or later before opting into React Native's SwiftPM integration. The React
Native 0.77.3 sample app in this repository continues to use CocoaPods.

The SwiftPM product currently supports Service Agent and host-supplied Employee
Agent credentials. Salesforce Mobile SDK sourced Employee Agent credentials
remain on the CocoaPods path; the SwiftPM product does not link
`SalesforceSDKCore`.

React Native 0.87.1 generates an autolinked aggregate package targeting iOS 15,
which cannot depend on this iOS 17 bridge even when the app targets iOS 17.
If your app must use SwiftPM with React Native 0.87.1, set its iOS deployment
target to 17 or later and patch the installed React Native generator at
`node_modules/react-native/scripts/spm/generate-spm-autolinking.js`:

```diff
-    platforms: [.iOS(.v15)],
+    platforms: [.iOS(.v17)],
```

Change the `platforms` line inside `generateAutolinkedPackageSwift`, which
generates the top-level `Autolinked` package. Do not edit the generated
`ios/build/generated/autolinking/Package.swift` directly; React Native
regenerates it. Keep the generator edit in your app's package-manager patch
mechanism so dependency reinstalls preserve it. After applying the patch, run
`npx react-native spm update` in an already integrated app, or run the normal
SwiftPM integration command for a new app. Confirm that the generated
`Autolinked` manifest declares iOS 17 before building. This workaround passed
a clean iOS simulator app build with React Native 0.87.1, but has not had a
runtime bridge smoke test. Installing this bridge does not apply the patch.
Alternatively, use CocoaPods with 0.87.1 or a React Native release whose
SwiftPM generator reads the app's iOS deployment target.

A clean iOS simulator app build passed with React Native `0.88.0-rc.4`, this
bridge installed from its npm tarball, and no React Native patch. That release
candidate includes the [deployment-target generator fix](https://github.com/react/react-native/commit/92564f33fdaa8f0e9968712863e7e00f7073cdf7).
SwiftPM remains experimental until a stable React Native release and a runtime
bridge smoke test are validated. CocoaPods remains the supported installation
path in the meantime.

### Android

- Link the Android library and register `AgentforcePackage` in your app.
- For Mobile SDK sourced Employee Agent credentials (see below), the host app must add the Salesforce React dependency and bootconfig + SDK init.

### JavaScript

Import the API from this package when the native module is linked:

```ts
import { AgentforceService } from '@salesforce/react-native-agentforce';
```

Use the sample app in `app/` as reference or replace with your own UI.

---

## Employee Agent: host app requirements

For **Employee Agent** with `source: 'salesforceMobileSdk'`, the host app must provide and initialize Salesforce Mobile SDK. Direct OAuth uses credentials supplied by the host app.

### Android

Add the Salesforce React dependency in your app’s `build.gradle` (e.g. `app/build.gradle`):

```gradle
implementation "com.salesforce.mobilesdk:SalesforceReact:13.1.1"
```

You must also configure **bootconfig** and perform **SDK initialization** (e.g. via react-native-force or your existing Salesforce Mobile SDK setup). Without these, Mobile SDK sourced Employee Agent auth will not work.

### iOS

Include the Salesforce Mobile SDK pods in your Podfile and perform **bootconfig** and **SDK initialization** as required for your app when using the Mobile SDK auth source.

---

## API Reference

### Employee Agent authentication

Employee Agent supports OAuth through Salesforce Mobile SDK or a host-managed token:

```ts
{ type: 'oauth', source: 'salesforceMobileSdk' }
{ type: 'oauth', source: 'direct', accessToken: string }
```

After Mobile SDK sign-in, configure the bridge with the account identity:

```ts
const account = await loginForEmployeeAgent();
await AgentforceService.configure({
  type: 'employee',
  instanceUrl: account.instanceUrl,
  organizationId: account.organizationId,
  userId: account.userId,
  authentication: { type: 'oauth', source: 'salesforceMobileSdk' },
});
```

For a host-managed OAuth flow, supply the access token with
`{ type: 'oauth', source: 'direct', accessToken }` and reconfigure when it changes.
Reconfiguring with only a refreshed token preserves the existing client and
conversation history. Changes to the user, organization, instance URL, authentication
source, agent, or creation-time settings can still rebuild the client.
Keep tokens in memory and omit them from logs. Call `AgentforceService.resetSettings()`
on host-managed logout or account switch. `logoutEmployeeAgent()` resets Agentforce
state before signing out of Mobile SDK. The legacy top-level `accessToken` remains
supported as a deprecated OAuth alias.

On iOS, the `salesforceMobileSdk` source requires the optional Mobile SDK integration
and a signed-in session before `configure()`. Missing session credentials reject
configuration without replacing the existing configuration. If the session disappears
later, conversation launch and send operations reject with a recoverable error;
SDK credential callbacks withhold the token and report the error through the logger
when log forwarding is enabled. Sign in and configure again before retrying.

### Appearance Customization

Pass an optional serializable `appearance` object to `configure()` to override Agentforce's
native colors, icons, visible labels, typography, and theme mode. Unspecified values preserve
the native SDK's defaults (or server branding when enabled).

```typescript
await AgentforceService.configure({
  type: 'service',
  serviceApiURL: 'https://example.salesforce.com',
  organizationId: '00Dxx0000001234',
  esDeveloperName: 'MyServiceAgent',
  appearance: {
    themeMode: 'system',
    lightColors: { chatBackground: '#FFFFFF', accent1: '#0176D3' },
    darkColors: { chatBackground: '#181818', accent1: '#78B9FF' },
    icons: {
      aiAgent: {
        ios: { light: 'BrandAgentLight', dark: 'BrandAgentDark' },
        android: { light: 'brand_agent_light', dark: 'brand_agent_dark' },
      },
    },
    displayNames: { inputTextPlaceholder: 'Ask Acme Assistant' },
    typography: { fontFamily: { type: 'generic', family: 'serif' } },
  },
});
```

- Colors must be `#RRGGBB` or `#AARRGGBB`.
- Icon keys and display-name keys are native Agentforce token names such as `aiAgent`,
  `actionSend`, `inputTextPlaceholder`, and `preChatTitle`. Unsupported keys reject
  `configure()` with a platform-specific error.
- `aiAgent` is the SDK's avatar/logo slot. Omit it to keep the default Agentforce asset.
- iOS icon values name image assets in the host application's asset catalog. Android values name
  host `drawable` resources. Keep resources from being removed by Android resource shrinking.
- Generic fonts support `default`, `sans-serif`, `serif`, `monospace`, and `cursive`. Bundled
  fonts use a registered iOS font name and Android `font` resource names per numeric weight.
- Typography style keys are native SDK token names. For example, Android uses
  `bodyFontScaleNeg2Regular` through `displayFontScale8Light`; each accepts `size`, `weight`
  (100-900), and an optional font family. Unsupported keys reject `configure()`.
- `agentLabel` remains the Employee Agent chat-header override and takes precedence over
  appearance-managed header text.
- The installed iOS SDK cannot combine a forced `themeMode` with sparse appearance overrides;
  use one or the other on iOS. Android supports both together.

### Core Methods

**Configure and launch:**

```typescript
import { AgentforceService } from '@salesforce/react-native-agentforce';

await AgentforceService.configure(config);
await AgentforceService.launchConversation();
```

**Launch modes:**

`launchConversation()` accepts an optional `initialMode` controlling how the UI opens:

```typescript
// Chat (text) — the default
await AgentforceService.launchConversation();

// Voice: opens directly in Voice mode. iOS shows the combined voice + text
// view (the user can switch back to text); Android shows the Voice view.
await AgentforceService.launchConversation({ initialMode: 'voice' });

// Voice-only: the dedicated Voice view with no text/interaction content
// (iOS `AgentforceVoiceView`, Android `AgentforceVoiceContainer`).
await AgentforceService.launchConversation({ initialMode: 'voiceOnly' });
```

Both `'voice'` and `'voiceOnly'` require the `enableVoice` feature flag; the
launch promise rejects when Voice is disabled or unavailable.

**Additional Context:**
Provide context at launch when the initial agent response needs it:

```typescript
await AgentforceService.launchConversation({
  additionalContext: {
    variables: [
      { name: 'userId', type: 'Text', value: '005xx0000001234' },
      { name: 'accountId', type: 'Text', value: '001xx0000001234' },
      { name: 'priority', type: 'Text', value: 'high' },
      { name: 'score', type: 'Number', value: 95.5 },
      { name: 'isVIP', type: 'Boolean', value: true },
      { name: 'createdDate', type: 'DateTime', value: '2026-03-06T10:00:00Z' },
    ],
  },
});
```

Call `setAdditionalContext()` after launch to update context on an active conversation.

**Supported types:**

- `Text` - String values
- `Number` - Numeric values
- `Boolean` - Boolean values
- `Date`, `DateTime` - ISO date strings
- `Object` - Object/map values
- `List` - Array values
- `Json`, `Money`, `Ref`, `Variable` - Additional Android SDK types

**Platform notes:**

- Android: Uses `AgentforceContextVariable` with case-sensitive type names
- iOS: Uses `AgentforceVariable` with `JSEncodableValue` enum; type is just a label
- Context persists for the current conversation session

### Custom React Native views on iOS

Register custom response components with `setViewProviderDelegate()` as usual. In a
bridgeless iOS app (such as React Native 0.83), also register the app's existing
React Native root view factory before showing an Agentforce conversation. For the
standard Swift `AppDelegate`, add this after creating `RCTReactNativeFactory`:

```swift
import ReactNativeAgentforce

let factory = RCTReactNativeFactory(delegate: delegate)
AgentforceReactNativeRootView.registerFactory { moduleName, properties in
  factory.rootViewFactory.view(
    withModuleName: moduleName,
    initialProperties: properties
  )
}
```

Use the same `factory` that starts the app's React Native runtime. Apps with a
legacy `RCTBridge` keep working without this registration. The registration also
hosts custom splash screens on bridgeless iOS. Call
`AgentforceReactNativeRootView.clearFactory()` when tearing down the React Native
runtime. If no factory is registered in a bridgeless app, the SDK logs an error
with the component name instead of silently attempting an unsupported legacy root.

For a custom response that sizes itself to its content, register the component in
JS and set its React Native root container to `flex: 0`. React Native's default
root container has `flex: 1`, which can measure as zero height when embedded in
the Agentforce conversation. Keep `flex: 1` for the main app and other full-screen
roots:

```js
import { AppRegistry } from 'react-native';
import { AgentforceService } from '@salesforce/react-native-agentforce';

AppRegistry.registerComponent('CustomAgentforceView', () => CustomAgentforceView);
AppRegistry.setRootViewStyleProvider(({ initialProps }) =>
  initialProps?.definition === 'AFMobileCustom/ersCaseServiceTypes' ? { flex: 0 } : { flex: 1 },
);

async function registerAgentforceViews() {
  await AgentforceService.setViewProviderDelegate({
    componentMap: {
      'AFMobileCustom/ersCaseServiceTypes': 'CustomAgentforceView',
    },
  });
}

// Await registerAgentforceViews() before launchConversation().
```

The component receives `definition` and `properties` props. If the app already
sets a root view style provider, add the conditional styling to that provider.

The React Native 0.77.3 sample uses a legacy `RCTBridge`, so it keeps
using the existing `RCTRootView` path without factory registration.

### Custom Splash Screen

Supply a custom welcome ("splash") screen shown on top of the conversation before
the user has interacted with an agent. The chat UI is fully native, so the splash
content is a React Native component hosted inside the native conversation view.
The SDK asks for a splash when the chat view is first shown and again whenever the
active agent changes, so you can show a splash for only some agents.

The splash renders in the conversation content region — below the top bar and above
the input bar (both stay interactive) — and moves up with the keyboard. It is
dismissed (animated away to reveal the conversation) when the user either chooses a
starter utterance or sends text from the input bar.

```typescript
import { AppRegistry, View, Text, Button } from 'react-native';
import { AgentforceService } from 'react-native-agentforce';

// 1. A splash component. It receives { agentId } as an initial prop and reports
//    the chosen utterance back to the SDK.
function WelcomeSplash({ agentId }: { agentId: string }) {
  return (
    <View>
      <Text>Welcome! How can I help?</Text>
      <Button
        title="Track my order"
        onPress={() => AgentforceService.selectSplashScreenUtterance(agentId, 'Track my order')}
      />
    </View>
  );
}

// 2. Register it with a unique component name.
AppRegistry.registerComponent('WelcomeSplash', () => WelcomeSplash);

// 3. Map agent IDs to that component name. Use '*' for a default that applies to
//    every agent without an explicit entry.
AgentforceService.setSplashScreenDelegate({
  componentMap: {
    '0XxABC0000001234': 'WelcomeSplash',
    '*': 'WelcomeSplash',
  },
});
```

When the user taps a suggested utterance, call
`AgentforceService.selectSplashScreenUtterance(agentId, utterance)` — the SDK
animates the splash away and sends the utterance into the conversation (running it
through `modifyUtterance` if a UI delegate is set). Call
`AgentforceService.clearSplashScreenDelegate()` to remove it.

---

### Dismissing the conversation

There are two ways to programmatically dismiss the chat UI, and they differ in what happens to the conversation:

```typescript
// Hide the chat but KEEP the conversation and its history.
// This is the programmatic equivalent of the in-chat close (X) button.
// A subsequent launchConversation() resumes where the user left off.
await AgentforceService.dismissConversation();

// End the conversation and DISCARD its history.
// The next launchConversation() starts a fresh conversation.
await AgentforceService.closeConversation();
```

Use `dismissConversation()` when you need to hide the chat on an event such as a
navigation request without losing history:

```typescript
AgentforceService.setNavigationDelegate({
  async onNavigate(request) {
    await AgentforceService.dismissConversation();
    if (request.type === 'link' && request.uri) {
      Linking.openURL(request.uri);
    }
  },
});
```

**Platform note (Android):** if the app navigates to a _different Android Activity_
and then reconfigures the agent, conversation state may still be rebuilt on the next
launch — a platform constraint independent of `dismissConversation()`. Staying within a
single Activity preserves history across dismiss/relaunch.

---

### Starting a fresh Service Agent conversation

Configure the agent once, then choose whether to resume or start fresh:

```typescript
// Reuse the current conversation and transcript, including an ended chat.
await AgentforceService.launchConversation();

// Start a fresh conversation, for example on the next opening after End Chat.
// This also works when the previous chat UI is still visible.
await AgentforceService.startNewConversation();
```

On iOS, `startNewConversation()` ends the previous Service Agent session if it
has not already ended, then creates a new client and conversation using the
applied configuration. It preserves registered delegates and prechat fields.
The new UI starts without the previous transcript; persisted Messaging data is
not deleted. Do not call `closeConversation()` first or generate a random native
session ID to request a fresh chat.

End Chat retains the transcript and permits reactivation by sending a message.
It is not a signal to repeatedly close/reset the SDK whenever an ended state is
observed. Use an explicit user action to call `startNewConversation()` instead.

Await each lifecycle call before starting another. Overlapping iOS configuration,
launch, restart, close, reset, or dismissal calls reject; handle the error in the
host UI and allow the user to retry after the pending operation completes. A
successful start-new promise confirms presentation, not completion of server-side
session initialization. Errors ending the outgoing session reject the call.

See the [Service Agent lifecycle validation](https://github.com/salesforce/AgentforceMobileSDK-ReactNative/blob/main/docs/service-agent-lifecycle.md)
for the manual regression checklist.

---

### Voice Options

Optionally configure per-session voice behaviors when calling `configure()`.
All fields are optional and default to "off"; omitting `voiceOptions`
preserves existing behavior.

```typescript
await AgentforceService.configure({
  type: 'service',
  serviceApiURL: 'https://example.salesforce.com',
  organizationId: '00Dxx0000001234',
  esDeveloperName: 'MyServiceAgent',
  voiceOptions: {
    // Auto-end the voice conversation after this many seconds
    // of continuous user silence. Omit to keep the session open.
    userSilenceTimeoutSeconds: 30,
  },
});
```

**Fields**

- `userSilenceTimeoutSeconds` _(number, optional)_ — Seconds of continuous
  user silence before the voice session auto-ends. Omit or pass `undefined`
  to disable. Non-positive values are treated as disabled by the native
  layer.

**Platform support:**

- Honored on both Service and Employee Agent paths on iOS and Android.

Voice options are immutable for the lifetime of a configured session;
re-configure to change them.

---

### Internal Flags (experimental)

Internal flags are SDK-managed toggles for experimental or in-development behavior. They are
distinct from the five app-facing feature flags (`enableMultiAgent`, `enableMultiModalInput`,
`enablePDFUpload`, `enableVoice`, `enableCustomViewProvider`) and are surfaced here so
integrators can opt into or out of specific SDK behaviors.

`InternalFlags` is a free-form `Record<string, boolean>` — a map of flag name → boolean passed
straight through to the native SDK. **The keys are the native SDK's own internal-flag names**
(e.g. `enableTokenStreaming`, `enableInlineCitation`), not bridge-defined aliases. The bridge
does not enumerate, rename, or validate them.

> ⚠️ **Not covered by API stability guarantees.** Any internal flag may be renamed, change its
> default, or be removed in a future SDK release without a semver-major bump. Do not build
> load-bearing product behavior on them.

**Reading and writing:**

Internal flags follow the same read/deferred-write pattern as feature flags — a value set via
`setInternalFlags` (or passed on the `internalFlags` config field) is persisted and applied the
next time `configure()` is called.

```typescript
import { AgentforceService, InternalFlags } from '@salesforce/react-native-agentforce';

// Read the flags that have been explicitly set (missing key = "use SDK default")
const flags: InternalFlags = await AgentforceService.getInternalFlags();

// Persist flags; applied on the next configure(). Keys are the native SDK's own flag names.
await AgentforceService.setInternalFlags({
  enableTokenStreaming: true,
  enableClosedCaptions: true,
});

// Or pass them inline on the config object
await AgentforceService.configure({
  type: 'service',
  serviceApiURL: 'https://service.salesforce.com',
  organizationId: '00Dxx0000001234',
  esDeveloperName: 'MyServiceAgent',
  internalFlags: { enableTokenStreaming: true },
});
```

**Semantics:**

- Values are booleans. An omitted flag falls back to the SDK's own default — a missing key is
  **not** the same as `false`.
- `getInternalFlags()` returns only the flags that were explicitly set (an empty object if none).
  It reflects stored values, not the running SDK's live state.
- Keys are the native SDK's own flag names, and the iOS and Android SDKs each recognize a
  **different set**. Setting a key the running platform's SDK doesn't recognize is a silent
  no-op — the value is stored and forwarded, but that SDK ignores unknown keys. Consult the
  native AgentforceSDK's internal-flag documentation for the keys valid on each platform.

## Voice Options

Configure voice-session behavior alongside the agent configuration:

```typescript
await AgentforceService.configure({
  type: 'service',
  serviceApiURL: 'https://service.salesforce.com',
  organizationId: '00Dxx0000001234',
  esDeveloperName: 'MyServiceAgent',
  voiceOptions: {
    userSilenceTimeoutSeconds: 30,
    autoEndWhileMuted: false,
    defaultClosedCaptionsEnabled: true,
  },
});
```

`defaultClosedCaptionsEnabled` applies only when the user has not previously
chosen a closed-caption state. The native SDK persists a user's explicit caption
choice, which always takes precedence over the configured default.

On iOS, `launchConversation` also accepts `voiceCloseBehavior: 'returnToChat' |
'dismissContainer'`. The default, `'returnToChat'`, preserves the existing
integrated Voice behavior. `'dismissContainer'` dismisses the entire Agentforce
presentation when Voice closes. Android retains its existing Voice close behavior.

---
