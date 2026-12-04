// Edge Function: ler-etiqueta  (fase 7 — IA da etiqueta azul)
// Recebe o caminho da foto da etiqueta azul no Storage (bucket PRIVADO "etiquetas"),
// manda para o Gemini 2.5 Flash e devolve { cliente, codigo_peca, quantidade } para o operador CONFERIR.
// A IA só sugere: quem registra o lote é o operador, na tela da Esmaltação.
//
// Chamada pelo celular da Esmaltação, logado:
//   supabase.functions.invoke('ler-etiqueta', { body: { path: '2026/12/04/<uuid>.jpg' } })
//
// Deploy (feito à parte — ver README):
//   supabase secrets set GEMINI_API_KEY=... --project-ref pbxdedltrnnsfihissuq
//   supabase functions deploy ler-etiqueta --project-ref pbxdedltrnnsfihissuq
// Nenhuma chave neste arquivo: GEMINI_API_KEY e SUPABASE_SERVICE_ROLE_KEY vêm do ambiente da função.

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "npm:@supabase/supabase-js@2";
import { encodeBase64 } from "jsr:@std/encoding@1/base64";

const GEMINI_KEY = Deno.env.get("GEMINI_API_KEY") || "";
const MODELO = "gemini-2.5-flash";
const BUCKET = "etiquetas";
const CAMINHO_OK = /^\d{4}\/\d{2}\/\d{2}\/[0-9a-f-]{36}\.(jpg|jpeg|png|webp)$/i;

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { ...CORS, "Content-Type": "application/json" } });

const ESQUEMA = {
  type: "OBJECT",
  properties: {
    cliente: { type: "STRING", nullable: true, description: "Nome do cliente escrito na etiqueta" },
    codigo_peca: { type: "STRING", nullable: true, description: "Código da peça escrito na etiqueta" },
    quantidade: { type: "INTEGER", nullable: true, description: "Quantidade de peças escrita na etiqueta" },
    legivel: { type: "BOOLEAN", description: "false se a foto estiver ilegível ou não for uma etiqueta" },
    observacao: { type: "STRING", nullable: true, description: "Dúvida de leitura, em poucas palavras" },
  },
  required: ["cliente", "codigo_peca", "quantidade", "legivel"],
};

const norm = (s: unknown) =>
  String(s ?? "").normalize("NFD").replace(/[̀-ͯ]/g, "").toUpperCase().replace(/[^A-Z0-9]/g, "");

// Encaixa o que a IA leu no cadastro (mesma grafia do sistema), sem inventar.
// Peça: só igual, ignorando traço/ponto/espaço (401.1 = 401-1; "50" NUNCA vira "502").
// Cliente: também aceita a etiqueta com palavras a mais ("MUELLER IND." = MUELLER), nunca um pedaço do nome.
function casar(lido: string | null, opcoes: string[], aceitaContido = false): { valor: string | null; cadastrado: boolean } {
  if (!lido) return { valor: null, cadastrado: false };
  const alvo = norm(lido);
  if (!alvo) return { valor: null, cadastrado: false };
  const exato = opcoes.find((o) => norm(o) === alvo);
  if (exato) return { valor: exato, cadastrado: true };
  if (aceitaContido) {
    const contidos = opcoes.filter((o) => { const n = norm(o); return n.length >= 4 && alvo.includes(n); });
    if (contidos.length === 1) return { valor: contidos[0], cadastrado: true };
  }
  return { valor: String(lido).trim(), cadastrado: false };
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json({ error: "Use POST." }, 405);
  if (!GEMINI_KEY) return json({ error: "A leitura automática da etiqueta ainda não foi configurada." }, 503);

  const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  try {
    // 1. Só usuário ativo da Esmaltação (ou admin)
    const jwt = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
    if (!jwt) return json({ error: "Faça login." }, 401);
    const { data: quem } = await sb.auth.getUser(jwt);
    if (!quem?.user) return json({ error: "Sessão inválida. Faça login de novo." }, 401);
    const { data: eu } = await sb.from("gaiola_usuarios").select("perfis, ativo").eq("id", quem.user.id).maybeSingle();
    const perfis: string[] = eu?.perfis ?? [];
    if (!eu?.ativo || !(perfis.includes("esmaltacao") || perfis.includes("admin"))) {
      return json({ error: "Só a Esmaltação lê etiqueta azul." }, 403);
    }

    // 2. Foto do Storage
    const { path } = await req.json().catch(() => ({}));
    if (typeof path !== "string" || !CAMINHO_OK.test(path)) return json({ error: "Caminho da foto inválido." }, 400);
    const { data: arquivo, error: erroArq } = await sb.storage.from(BUCKET).download(path);
    if (erroArq || !arquivo) return json({ error: "Não encontrei a foto da etiqueta." }, 404);
    if (arquivo.size > 6 * 1024 * 1024) return json({ error: "Foto grande demais." }, 413);
    const base64 = encodeBase64(new Uint8Array(await arquivo.arrayBuffer()));
    const mime = arquivo.type && arquivo.type.startsWith("image/") ? arquivo.type : "image/jpeg";

    // 3. Cadastros como dica (a IA prefere a grafia do sistema)
    const [{ data: clientes }, { data: pecas }] = await Promise.all([
      sb.from("gaiola_clientes").select("nome").eq("ativo", true).limit(300),
      sb.from("gaiola_pecas").select("codigo, cliente").eq("ativo", true).limit(800),
    ]);
    const nomesClientes = (clientes ?? []).map((c: { nome: string }) => c.nome);
    const codigosPecas = (pecas ?? []).map((p: { codigo: string }) => p.codigo);

    const prompt =
      `Esta é a FOTO de uma ETIQUETA AZUL presa a um lote de peças (trempes de fogão) que chegou de fora para ser esmaltado ` +
      `na fábrica TREMPS. Leia na etiqueta: o CLIENTE, o CÓDIGO DA PEÇA e a QUANTIDADE de peças.\n` +
      `Regras:\n` +
      `- Copie exatamente o que está escrito. Não invente: se um campo não estiver legível, devolva null nele.\n` +
      `- A quantidade é um número inteiro de peças (sem pontos de milhar).\n` +
      `- Se o texto bater com um destes clientes cadastrados, use a grafia do cadastro: ${nomesClientes.slice(0, 150).join(" | ") || "(nenhum)"}.\n` +
      `- Se o código bater com uma destas peças cadastradas, use a grafia do cadastro: ${codigosPecas.slice(0, 400).join(" | ") || "(nenhuma)"}.\n` +
      `- Se a foto não for uma etiqueta ou estiver ilegível, devolva legivel = false.\n` +
      `Responda SOMENTE com o JSON pedido.`;

    // 4. Gemini (até 25 s)
    const ctrl = new AbortController();
    const t = setTimeout(() => ctrl.abort(), 25000);
    let r: Response;
    try {
      r = await fetch(`https://generativelanguage.googleapis.com/v1beta/models/${MODELO}:generateContent`, {
        method: "POST",
        signal: ctrl.signal,
        headers: { "x-goog-api-key": GEMINI_KEY, "content-type": "application/json" },
        body: JSON.stringify({
          contents: [{ role: "user", parts: [{ inline_data: { mime_type: mime, data: base64 } }, { text: prompt }] }],
          generationConfig: {
            temperature: 0, maxOutputTokens: 400, responseMimeType: "application/json",
            responseSchema: ESQUEMA, thinkingConfig: { thinkingBudget: 0 },
          },
        }),
      });
    } finally {
      clearTimeout(t);
    }
    if (!r.ok) {
      console.error("gemini", r.status, (await r.text()).slice(0, 500));
      return json({ error: "A IA não respondeu agora. Preencha à mão." }, r.status === 429 || r.status === 503 ? r.status : 502);
    }
    const d = await r.json();
    // deno-lint-ignore no-explicit-any
    const bruto = (d?.candidates?.[0]?.content?.parts || []).map((p: any) => p.text || "").join("").replace(/```json|```/g, "").trim();
    // deno-lint-ignore no-explicit-any
    let o: any;
    try { o = JSON.parse(bruto); } catch (_) { return json({ error: "A IA não conseguiu ler a etiqueta. Preencha à mão." }, 502); }

    // 5. Confere com o cadastro e devolve
    const qtd = Number.isInteger(o?.quantidade) && o.quantidade > 0 && o.quantidade < 1_000_000 ? o.quantidade : null;
    const cli = casar(o?.cliente ?? null, nomesClientes, true);
    const pec = casar(o?.codigo_peca ? String(o.codigo_peca).toUpperCase() : null, codigosPecas);
    return json({
      ok: true,
      legivel: o?.legivel !== false,
      cliente: cli.valor,
      codigo_peca: pec.valor,
      quantidade: qtd,
      cadastrado: { cliente: cli.cadastrado, codigo_peca: pec.cadastrado },
      observacao: o?.observacao ? String(o.observacao).slice(0, 200) : null,
      modelo: MODELO,
      lido: { cliente: o?.cliente ?? null, codigo_peca: o?.codigo_peca ?? null, quantidade: o?.quantidade ?? null }, // o que a IA leu, sem ajuste
    });
  } catch (e) {
    const msg = e instanceof Error ? (e.name === "AbortError" ? "A IA demorou demais." : e.message) : String(e);
    return json({ error: msg }, 500);
  }
});
