import test from 'node:test';
import assert from 'node:assert/strict';
import { modelConfig, oauthProvidersForAuth, safeModelError } from '../model-config.mjs';

test('modelConfig supports personal account OAuth modes for Gemini, ChatGPT, and Claude without API keys', () => {
  const prevAuth = process.env.POKI_AGENT_AUTH;
  const prevModel = process.env.POKI_AGENT_MODEL;
  const prevKey = process.env.OPENAI_API_KEY;
  try {
    delete process.env.POKI_AGENT_AUTH;
    delete process.env.POKI_AGENT_MODEL;
    delete process.env.OPENAI_API_KEY;

    const gemini = modelConfig({ auth: 'gemini' });
    assert.equal(gemini.auth, 'gemini');
    assert.match(gemini.model, /gemini/);
    assert.deepEqual(oauthProvidersForAuth('gemini'), {
      loginId: 'google-antigravity',
      candidates: ['google-antigravity', 'google-gemini-cli'],
      label: 'Gemini (Antigravity)',
    });

    const claude = modelConfig({ auth: 'claude' });
    assert.equal(claude.auth, 'claude');
    assert.match(claude.model, /claude/);
    assert.deepEqual(oauthProvidersForAuth('claude'), {
      loginId: 'anthropic',
      candidates: ['anthropic'],
      label: 'Claude',
    });

    const chatgpt = modelConfig({ auth: 'chatgpt' });
    assert.equal(chatgpt.auth, 'chatgpt');
    assert.equal(oauthProvidersForAuth('chatgpt').label, 'ChatGPT');

    assert.throws(() => modelConfig({ auth: 'invalid-provider' }), /chatgpt, gemini, claude, or api-key/);
  } finally {
    if (prevAuth === undefined) delete process.env.POKI_AGENT_AUTH; else process.env.POKI_AGENT_AUTH = prevAuth;
    if (prevModel === undefined) delete process.env.POKI_AGENT_MODEL; else process.env.POKI_AGENT_MODEL = prevModel;
    if (prevKey === undefined) delete process.env.OPENAI_API_KEY; else process.env.OPENAI_API_KEY = prevKey;
  }
});

test('safeModelError scrubs Gemini, Claude, OpenAI, and Bearer credentials from error messages', () => {
  const leaked = new Error(
    'Failed with Bearer ya29.a0AfB_secretGoogleAccessToken12345 and sk-ant-oat01-secretClaudeToken987654 and AIzaSyD1234567890abcdefghijklmnopqrstuv'
  );
  const safe = safeModelError(leaked);
  assert.doesNotMatch(safe, /ya29\.a0AfB/);
  assert.doesNotMatch(safe, /sk-ant-oat01/);
  assert.doesNotMatch(safe, /AIzaSyD12345/);
  assert.match(safe, /\[redacted\]/);
});
