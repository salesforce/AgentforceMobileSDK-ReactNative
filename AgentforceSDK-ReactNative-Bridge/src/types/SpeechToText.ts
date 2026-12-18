/** JSON values accepted by native speech provider factories. */
export type SpeechToTextValue =
  | null
  | boolean
  | number
  | string
  | SpeechToTextValue[]
  | { [key: string]: SpeechToTextValue };

/**
 * Selects an app-registered native provider for composer dictation.
 * Independent of enableVoice and voiceOptions. Native integration is required;
 * this contract alone does not enable dictation. Omission disables dictation.
 */
export interface SpeechToTextConfiguration {
  /** Nonempty, case-sensitive ID registered on each native platform. */
  providerId: string;
  /** JSON-only factory options. Keep credentials in native secure storage. */
  options?: { [key: string]: SpeechToTextValue };
}

export type SpeechToTextErrorCode =
  | 'STT_INVALID_CONFIGURATION'
  | 'STT_UNAVAILABLE'
  | 'STT_UNKNOWN_PROVIDER'
  | 'STT_PROVIDER_IN_USE';
