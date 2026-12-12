// Shared adapter: lets ZED work with any AI company's key that the admin adds.
// Requests and answers stay in Google Gemini's format, so the ZED app never needs to change.

export const DEFAULT_MODEL: Record<string, string> = {
  gemini: 'gemini-2.5-flash',
  openai: 'gpt-4o-mini',
  anthropic: 'claude-haiku-4-5',
  groq: 'llama-3.3-70b-versatile',
  openrouter: 'openai/gpt-4o-mini',
  mistral: 'mistral-small-latest',
  deepseek: 'deepseek-chat',
  xai: 'grok-3-mini',
  together: 'meta-llama/Llama-3.3-70B-Instruct-Turbo',
}

// Web addresses for companies that use the common "chat/completions" format
const BASE: Record<string, string> = {
  openai: 'https://api.openai.com/v1',
  groq: 'https://api.groq.com/openai/v1',
  openrouter: 'https://openrouter.ai/api/v1',
  mistral: 'https://api.mistral.ai/v1',
  deepseek: 'https://api.deepseek.com/v1',
  xai: 'https://api.x.ai/v1',
  together: 'https://api.together.xyz/v1',
}

export function detect(key: string): string {
  if (key.startsWith('AIza')) return 'gemini'
  if (key.startsWith('sk-ant-')) return 'anthropic'
  if (key.startsWith('sk-or-')) return 'openrouter'
  if (key.startsWith('gsk_')) return 'groq'
  if (key.startsWith('xai-')) return 'xai'
  return 'openai'
}

export type KeyRow = { key: string; provider?: string | null; base_url?: string | null; default_model?: string | null }
export type AIResult = { ok: boolean; status: number; model: string; data: any }

const gemini = (text: string) => ({ candidates: [{ content: { role: 'model', parts: [{ text }] }, finishReason: 'STOP' }] })

export async function callAI(row: KeyRow, wantModel: string, g: any): Promise<AIResult> {
  const provider = row.provider || detect(row.key)
  const model = provider === 'gemini' ? wantModel : row.default_model || DEFAULT_MODEL[provider] || 'gpt-4o-mini'
  const sys = (g.systemInstruction?.parts || []).map((p: any) => p.text || '').join('\n')
  const turns = (g.contents || []).map((c: any) => ({ role: c.role === 'model' ? 'assistant' : 'user', text: (c.parts || []).map((p: any) => p.text || '').join('') }))
  const max = g.generationConfig?.maxOutputTokens || 2048
  try {
    if (provider === 'gemini') {
      const r = await fetch(`https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'x-goog-api-key': row.key },
        body: JSON.stringify({ contents: g.contents, systemInstruction: g.systemInstruction, generationConfig: g.generationConfig }),
      })
      return { ok: r.ok, status: r.status, model, data: r.ok ? await r.json() : await r.text() }
    }
    if (provider === 'anthropic') {
      const r = await fetch('https://api.anthropic.com/v1/messages', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'x-api-key': row.key, 'anthropic-version': '2023-06-01' },
        body: JSON.stringify({ model, max_tokens: max, system: sys || undefined, messages: turns.map((t: any) => ({ role: t.role, content: t.text })) }),
      })
      if (!r.ok) return { ok: false, status: r.status, model, data: await r.text() }
      const j = await r.json()
      return { ok: true, status: 200, model, data: gemini((j.content || []).map((b: any) => b.text || '').join('')) }
    }
    const base = String(row.base_url || BASE[provider] || '').replace(/\/+$/, '')
    if (!base) return { ok: false, status: 400, model, data: 'No web address is set for this ' + provider + ' key' }
    const r = await fetch(base + '/chat/completions', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Authorization: 'Bearer ' + row.key },
      body: JSON.stringify({ model, max_tokens: max, messages: [...(sys ? [{ role: 'system', content: sys }] : []), ...turns.map((t: any) => ({ role: t.role, content: t.text }))] }),
    })
    if (!r.ok) return { ok: false, status: r.status, model, data: await r.text() }
    const j = await r.json()
    return { ok: true, status: 200, model, data: gemini(j.choices?.[0]?.message?.content || '') }
  } catch (e) {
    return { ok: false, status: 0, model, data: 'network error: ' + String(e) }
  }
}
