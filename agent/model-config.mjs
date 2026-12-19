const DEFAULT_MODELS = {
  chatgpt: 'gpt-6.1-terra',
  gemini: 'gemini-3.8-flash',
  claude: 'claude-sonnet-5-5',
  'api-key': 'gpt-6.1-terra',
};

export function modelConfig(options = {}) {
  const auth = options.auth ?? process.env.POKI_AGENT_AUTH ?? (process.env.OPENAI_API_KEY ? 'api-key' : 'chatgpt');
  if (!['api-key', 'chatgpt', 'gemini', 'claude'].includes(auth)) {
    throw new Error('Set POKI_AGENT_AUTH to chatgpt, gemini, claude, or api-key.');
  }
  const model = options.model ?? process.env.POKI_AGENT_MODEL ?? DEFAULT_MODELS[auth] ?? 'gpt-6.1-terra';
  const serviceTier = options.serviceTier ?? process.env.POKI_AGENT_SERVICE_TIER ?? 'priority';
  if (!model) throw new Error('Set POKI_AGENT_MODEL or pass --model with a model available to your account.');
  if (serviceTier !== undefined && !['default', 'auto', 'fast', 'priority', 'flex', 'ultrafast'].includes(serviceTier)) {
    throw new Error('Invalid service tier. Set POKI_AGENT_SERVICE_TIER=default for the standard tier.');
  }
  const baseUrl = process.env.OPENAI_BASE_URL;
  if (baseUrl) {
    const url = new URL(baseUrl);
    if (auth !== 'api-key' || url.username || url.password || url.search || url.hash ||
        !(url.href === 'https://api.openai.com/v1' || url.href === 'https://api.openai.com/v1/' ||
          url.protocol === 'http:' && ['127.0.0.1', 'localhost', '[::1]'].includes(url.hostname))) {
      throw new Error('OPENAI_BASE_URL must be the OpenAI API or a local development server, and requires api-key mode.');
    }
  }
  return { auth, model, serviceTier, baseUrl };
}

export function oauthProvidersForAuth(auth) {
  switch (auth) {
    case 'gemini': return { loginId: 'google-antigravity', candidates: ['google-antigravity', 'google-gemini-cli'], label: 'Gemini (Antigravity)' };
    case 'claude': return { loginId: 'anthropic', candidates: ['anthropic'], label: 'Claude' };
    default: return { loginId: 'openai', candidates: ['openai', 'openai-codex'], label: 'ChatGPT' };
  }
}

export function safeModelError(error) {
  const raw = String(error?.message ?? error ?? 'Model request failed');
  const envCleared = [
    process.env.OPENAI_API_KEY,
    process.env.ANTHROPIC_API_KEY,
    process.env.GEMINI_API_KEY,
    process.env.POKI_IPHONE_PASSCODE,
  ].filter(Boolean).reduce((text, secret) => text.replaceAll(secret, '[redacted]'), raw);

  return envCleared
    .replace(/(Bearer\s+)[A-Za-z0-9._~+/=-]{12,}/gi, '$1[redacted]')
    .replace(/\bsk-ant-[A-Za-z0-9_-]{10,}\b/g, '[redacted]')
    .replace(/\bsk-(?:proj-|or-v1-|live-)?[A-Za-z0-9_-]{14,}\b/g, '[redacted]')
    .replace(/\bAIza[0-9A-Za-z_-]{20,}\b/g, '[redacted]')
    .replace(/\bya29\.[0-9A-Za-z._-]{16,}\b/g, '[redacted]');
}
