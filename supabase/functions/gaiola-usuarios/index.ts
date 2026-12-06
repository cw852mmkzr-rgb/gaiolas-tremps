// Edge Function: gaiola-usuarios
// Cria e altera usuários do app de gaiolas (login = usuário + PIN de 6 dígitos).
// Só quem tem perfil "admin" em gaiola_usuarios pode chamar.
//
// Chamada pelo site (logado como admin):
//   supabase.functions.invoke('gaiola-usuarios', { body: { acao: 'criar', usuario, nome, pin, perfis } })
//   supabase.functions.invoke('gaiola-usuarios', { body: { acao: 'alterar', id, nome?, perfis?, ativo?, pin? } })

import { createClient } from "npm:@supabase/supabase-js@2";

const PERFIS = ["producao", "esmaltacao", "expedicao", "retrabalho", "pcp", "gerencia", "admin"];
const DOMINIO = "gaiolas.local";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function resposta(corpo: unknown, status = 200): Response {
  return new Response(JSON.stringify(corpo), {
    status,
    headers: { ...cors, "Content-Type": "application/json" },
  });
}

function validarPerfis(perfis: unknown): string[] {
  if (!Array.isArray(perfis) || perfis.length === 0) throw new Error("Escolha pelo menos um perfil.");
  const lista = [...new Set(perfis.map((p) => String(p)))];
  for (const p of lista) if (!PERFIS.includes(p)) throw new Error(`Perfil inválido: ${p}`);
  return lista;
}

function validarPin(pin: unknown): string {
  const s = String(pin ?? "");
  if (!/^\d{6}$/.test(s)) throw new Error("O PIN precisa ter exatamente 6 números.");
  return s;
}

function validarNome(nome: unknown): string {
  const s = String(nome ?? "").trim();
  if (s.length < 1 || s.length > 60) throw new Error("Informe o nome (até 60 letras).");
  return s;
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return resposta({ error: "Use POST." }, 405);

  const admin = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
    { auth: { persistSession: false, autoRefreshToken: false } },
  );

  try {
    // 1. Quem está chamando?
    const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "");
    if (!token) return resposta({ error: "Faça login." }, 401);
    const { data: quem, error: erroQuem } = await admin.auth.getUser(token);
    if (erroQuem || !quem?.user) return resposta({ error: "Sessão inválida. Faça login de novo." }, 401);

    const { data: eu } = await admin
      .from("gaiola_usuarios").select("id, perfis, ativo").eq("id", quem.user.id).maybeSingle();
    if (!eu || !eu.ativo || !(eu.perfis as string[]).includes("admin")) {
      return resposta({ error: "Só o administrador pode gerenciar usuários." }, 403);
    }

    const body = await req.json().catch(() => ({}));

    // 2. Criar
    if (body.acao === "criar") {
      const usuario = String(body.usuario ?? "").trim().toLowerCase();
      if (!/^[a-z0-9._-]{3,30}$/.test(usuario)) {
        throw new Error("Usuário: de 3 a 30 letras minúsculas, números, ponto, traço ou _.");
      }
      const nome = validarNome(body.nome);
      const pin = validarPin(body.pin);
      const perfis = validarPerfis(body.perfis);

      const { data: existe } = await admin.from("gaiola_usuarios").select("id").eq("usuario", usuario).maybeSingle();
      if (existe) throw new Error(`O usuário "${usuario}" já existe.`);

      const { data: criado, error: erroCriar } = await admin.auth.admin.createUser({
        email: `${usuario}@${DOMINIO}`,
        password: pin,
        email_confirm: true,
        user_metadata: { nome },
      });
      if (erroCriar || !criado?.user) throw new Error(erroCriar?.message ?? "Não foi possível criar o login.");

      const { error: erroTabela } = await admin.from("gaiola_usuarios")
        .insert({ id: criado.user.id, usuario, nome, perfis });
      if (erroTabela) {
        await admin.auth.admin.deleteUser(criado.user.id);   // desfaz o login se o cadastro falhar
        throw new Error(erroTabela.message);
      }
      return resposta({ ok: true, id: criado.user.id, usuario });
    }

    // 3. Alterar (nome, perfis, ativo/bloqueado, novo PIN)
    if (body.acao === "alterar") {
      const id = String(body.id ?? "");
      const { data: alvo } = await admin.from("gaiola_usuarios").select("*").eq("id", id).maybeSingle();
      if (!alvo) throw new Error("Usuário não encontrado.");

      const mudancas: Record<string, unknown> = {};
      if (body.nome !== undefined) mudancas.nome = validarNome(body.nome);
      if (body.perfis !== undefined) mudancas.perfis = validarPerfis(body.perfis);
      if (body.ativo !== undefined) mudancas.ativo = Boolean(body.ativo);

      if (id === eu.id) {
        if (mudancas.ativo === false) throw new Error("Você não pode bloquear o seu próprio usuário.");
        if (mudancas.perfis && !(mudancas.perfis as string[]).includes("admin")) {
          throw new Error("Você não pode tirar o perfil admin de você mesmo.");
        }
      }

      const authUpdate: Record<string, unknown> = {};
      if (body.pin !== undefined && body.pin !== null && body.pin !== "") authUpdate.password = validarPin(body.pin);
      if (mudancas.ativo === false) authUpdate.ban_duration = "876000h";   // bloqueia o login
      if (mudancas.ativo === true) authUpdate.ban_duration = "none";
      if (Object.keys(authUpdate).length) {
        const { error } = await admin.auth.admin.updateUserById(id, authUpdate);
        if (error) throw new Error(error.message);
      }
      if (Object.keys(mudancas).length) {
        const { error } = await admin.from("gaiola_usuarios").update(mudancas).eq("id", id);
        if (error) throw new Error(error.message);
      }
      return resposta({ ok: true });
    }

    return resposta({ error: "Ação inválida. Use 'criar' ou 'alterar'." }, 400);
  } catch (e) {
    return resposta({ error: e instanceof Error ? e.message : String(e) }, 400);
  }
});
