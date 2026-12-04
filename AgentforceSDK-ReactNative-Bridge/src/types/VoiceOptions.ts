/*
 * Copyright (c) 2024-present, salesforce.com, inc. All rights reserved.
 */

/**
 * Optional behavioral configuration for voice conversations.
 *
 * Pass via `AgentforceService.configure({ ..., voiceOptions: { ... } })`
 * to opt into per-session voice behaviors. All fields default to "off"
 * when omitted; supplying no `voiceOptions` preserves existing behavior.
 *
 * Voice options are immutable for the lifetime of a configured session.
 * Re-configure to change them; changes take effect on the next voice
 * session, not any session that is already active.
 */
export interface VoiceOptions {
  /**
   * Auto-end the voice conversation after this many seconds of continuous
   * user silence.
   *
   * `undefined` (default) disables auto-end — the conversation stays open
   * until the user closes it or the connection drops. Non-positive values
   * are treated as disabled.
   *
   * Units: seconds (matches the native iOS `TimeInterval` type).
   */
  userSilenceTimeoutSeconds?: number;

  /**
   * Whether the {@link userSilenceTimeoutSeconds} deadline keeps running while
   * the microphone is muted.
   *
   * `false` (default) preserves the original behavior: muting pauses the
   * silence timer, because a muted mic reports near-silence that would
   * otherwise be miscounted — so a user who mutes is never auto-ended. Set
   * `true` to count muted time as silence: the conversation then auto-ends
   * after the timeout even if the user muted and walked away.
   *
   * Has no effect when {@link userSilenceTimeoutSeconds} is unset.
   */
  autoEndWhileMuted?: boolean;

  /**
   * Whether closed captions start enabled for a first-time voice user.
   *
   * `false` (default) preserves the existing off-by-default behavior. Once a
   * user has changed the closed-captions setting, their saved choice takes
   * precedence over this default on future voice sessions.
   *
   * Has no effect when the native SDK's closed-captions feature gate is off.
   */
  defaultClosedCaptionsEnabled?: boolean;

  /**
   * Whether custom voice transcription is enabled.
   */
  customVoiceTranscribe?: boolean;

  /**
   * Maximum duration (in seconds) for a single custom voice recording.
   *
   * When set to a positive number (e.g. `1200` for 20 minutes), recording
   * automatically stops once this limit is reached and emits
   * `onSpeechAudioRecorded` with the captured audio file.
   * `undefined` or non-positive values disable the limit.
   */
  maxRecordingDurationSeconds?: number;
}

/**
 * Event payload emitted when audio recording completes.
 */
export interface SpeechAudioRecordedEvent {
  audioUri: string;
  filePath?: string;
  requestId?: string;
}
