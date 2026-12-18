jest.mock('react-native', () => ({
  Platform: { OS: 'ios' },
  NativeModules: {
    AgentforceModule: {
      configureWithConfig: jest.fn().mockResolvedValue({ success: true }),
      configure: jest.fn().mockResolvedValue({ success: true }),
      getSpeechToTextContractVersion: jest.fn().mockResolvedValue(1),
      getFeatureFlags: jest.fn().mockResolvedValue({ enableVoice: false }),
      getInternalFlags: jest.fn().mockResolvedValue({}),
    },
  },
  NativeEventEmitter: jest.fn().mockImplementation(() => ({ addListener: jest.fn() })),
}));

import { NativeModules, Platform } from 'react-native';
import AgentforceService from '../AgentforceService';
import type { AgentConfig, SpeechToTextConfiguration, SpeechToTextValue } from '../../index';

const native = NativeModules.AgentforceModule;
const configurations: AgentConfig[] = [
  {
    type: 'service',
    serviceApiURL: 'https://example.com',
    organizationId: 'org',
    esDeveloperName: 'agent',
  },
  {
    type: 'employee',
    instanceUrl: 'https://example.com',
    organizationId: 'org',
    userId: 'user',
    authentication: { type: 'oauth', source: 'direct', accessToken: 'token' },
  },
];

beforeEach(() => {
  jest.clearAllMocks();
  native.getSpeechToTextContractVersion = jest.fn().mockResolvedValue(1);
});

describe.each(['ios', 'android'])('%s composer speech contract', platform => {
  beforeEach(() => {
    (Platform as { OS: string }).OS = platform;
  });
  const configure = () => (platform === 'ios' ? native.configureWithConfig : native.configure);

  it.each(configurations)(
    'forwards JSON provider selection for $type without voice flags',
    async config => {
      const speechToText: SpeechToTextConfiguration = {
        providerId: 'app.engine',
        options: { locale: 'en-US', nested: [true, null, 1, { mode: 'cloud' }] },
      };
      await AgentforceService.configure({ ...config, speechToText });
      expect(configure()).toHaveBeenCalledWith(expect.objectContaining({ speechToText }));
    },
  );

  it.each(configurations)(
    'skips the capability query for $type without a provider',
    async config => {
      await AgentforceService.configure(config);
      expect(native.getSpeechToTextContractVersion).not.toHaveBeenCalled();
      expect(configure()).toHaveBeenCalledWith(
        expect.not.objectContaining({ speechToText: expect.anything() }),
      );
    },
  );

  it('does not require a capability method when no provider is selected', async () => {
    delete native.getSpeechToTextContractVersion;
    await AgentforceService.configure(configurations[0]);
    expect(configure()).toHaveBeenCalled();
    expect(configure().mock.calls[0][0]).not.toHaveProperty('speechToText');
  });

  it.each([undefined, 0, 2])(
    'rejects missing or incompatible native support (%s)',
    async version => {
      native.getSpeechToTextContractVersion =
        version === undefined ? undefined : jest.fn().mockResolvedValue(version);
      await expect(
        AgentforceService.configure({
          ...configurations[0],
          speechToText: { providerId: 'app.engine' },
        }),
      ).rejects.toMatchObject({ code: 'STT_UNAVAILABLE' });
      expect(configure()).not.toHaveBeenCalled();
    },
  );

  const cycle: Record<string, unknown> = {};
  cycle.self = cycle;
  it.each([
    null,
    true,
    {},
    { providerId: '' },
    { providerId: ' engine' },
    { providerId: 'engine', extra: true },
    { providerId: 'engine', options: [] },
    ...[() => {}, undefined, NaN, Infinity, BigInt(1), new Date(), cycle, Symbol('bad')].map(
      value => ({ providerId: 'engine', options: { value } }),
    ),
  ])('rejects invalid configuration before native configure: %p', async speechToText => {
    await expect(
      AgentforceService.configure({ ...configurations[0], speechToText } as AgentConfig),
    ).rejects.toMatchObject({ code: 'STT_INVALID_CONFIGURATION' });
    expect(native.getSpeechToTextContractVersion).not.toHaveBeenCalled();
    expect(configure()).not.toHaveBeenCalled();
  });

  it('rejects provider selection on the legacy config instead of silently dropping it', async () => {
    const { type, ...legacy } = configurations[0];
    void type;
    await expect(
      AgentforceService.configure({
        ...legacy,
        speechToText: { providerId: 'app.engine' },
      } as AgentConfig),
    ).rejects.toMatchObject({ code: 'STT_INVALID_CONFIGURATION' });
    expect(configure()).not.toHaveBeenCalled();
  });

  it('propagates actionable native registry errors', async () => {
    configure().mockRejectedValueOnce(
      Object.assign(new Error('Register app.engine first'), { code: 'STT_UNKNOWN_PROVIDER' }),
    );
    await expect(
      AgentforceService.configure({
        ...configurations[0],
        speechToText: { providerId: 'app.engine' },
      }),
    ).rejects.toMatchObject({ code: 'STT_UNKNOWN_PROVIDER' });
  });
});

const jsonValue: SpeechToTextValue = { locale: ['en-US', null], cloud: true };
void jsonValue;
// @ts-expect-error Callbacks are not JSON provider options.
const invalidValue: SpeechToTextValue = () => {};
void invalidValue;
