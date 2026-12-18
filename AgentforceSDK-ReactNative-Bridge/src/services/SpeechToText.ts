import type { SpeechToTextErrorCode } from '../types/SpeechToText';

function fail(code: SpeechToTextErrorCode, message: string): never {
  throw Object.assign(new Error(message), { code });
}

function isObject(value: unknown): value is Record<string, unknown> {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) return false;
  const prototype = Object.getPrototypeOf(value);
  return prototype === Object.prototype || prototype === null;
}

function validateJSON(value: unknown, ancestors = new Set<object>()): void {
  if (value === null || typeof value === 'string' || typeof value === 'boolean') return;
  if (typeof value === 'number' && Number.isFinite(value)) return;
  if (typeof value !== 'object' || value === null || ancestors.has(value)) {
    fail(
      'STT_INVALID_CONFIGURATION',
      'speechToText.options must contain finite JSON values without cycles.',
    );
  }
  if (!Array.isArray(value) && !isObject(value)) {
    fail(
      'STT_INVALID_CONFIGURATION',
      'speechToText.options must contain only plain JSON objects and arrays.',
    );
  }
  if (Object.getOwnPropertySymbols(value).length) {
    fail('STT_INVALID_CONFIGURATION', 'speechToText.options cannot contain symbol keys.');
  }
  ancestors.add(value);
  // Array.from visits sparse entries too, so holes cannot silently become null.
  for (const child of Array.isArray(value) ? Array.from(value) : Object.values(value)) {
    validateJSON(child, ancestors);
  }
  ancestors.delete(value);
}

/** Bridge API handshake. This customer preview does not imply newer native composer guarantees. */
export async function validateSpeechToText(
  value: unknown,
  nativeModule: { getSpeechToTextContractVersion?: () => Promise<number> },
): Promise<void> {
  if (value === undefined) return;
  if (
    !isObject(value) ||
    Object.keys(value).some(key => key !== 'providerId' && key !== 'options') ||
    typeof value.providerId !== 'string' ||
    !value.providerId.trim() ||
    value.providerId !== value.providerId.trim()
  ) {
    fail(
      'STT_INVALID_CONFIGURATION',
      'speechToText requires a nonempty providerId without surrounding whitespace and optional JSON options.',
    );
  }
  if (value.options !== undefined) {
    if (!isObject(value.options)) {
      fail('STT_INVALID_CONFIGURATION', 'speechToText.options must be a JSON object.');
    }
    validateJSON(value.options);
  }
  if (
    typeof nativeModule.getSpeechToTextContractVersion !== 'function' ||
    (await nativeModule.getSpeechToTextContractVersion()) !== 1
  ) {
    fail(
      'STT_UNAVAILABLE',
      'This native bridge does not support composer speech-to-text providers. Install and rebuild with a bridge implementing speech-to-text contract v1.',
    );
  }
}
