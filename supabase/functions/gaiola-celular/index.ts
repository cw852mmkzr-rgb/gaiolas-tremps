// Edge Function: gaiola-celular
// Celular pareado entra SEM usuário/PIN: troca o token do pareamento por uma
// sessão da "conta interna" do celular (usuário cel-xxxx, perfil = setor).
// Publicada com verify_jwt = false: quem prova a identidade é o token do pareamento
// (64 caracteres aleatórios, guardado só no celular; no banco fica só o hash).
//
// Chamada pelo celular:
//   supabase.functions.invoke('gaiola-celular', { body: { token } })
//   -> { token_hash }  e o celular faz  supabase.auth.verifyOtp({ token_hash, type: 'email' })

import { createClient } from "npm:@supabase/supabase-js@2";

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

function senhaAleatoria(): string {
  const b = new Uint8Array(32);
  crypto.getRandomValues(b);
  return Array.from(b, (x) => x.toString(16).padStart(2, "0")).join("");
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
    const corpo = await req.json().catch(() => ({}));
    const token = String(corpo?.token ?? "");
    if (!/^[0-9a-f]{40,80}$/i.test(token)) return resposta({ error: "Este celular não está pareado." }, 401);

    // 1. Qual celular é esse?
    const { data: cel, error: e1 } = await admin.rpc("_gaiola_conta_celular", { p_token: token });
    if (e1) throw e1;
    if (!cel) return resposta({ error: "Este celular não está pareado. Peça o QR de ativação ao administrador." }, 401);
    if (!cel.ativo) return resposta({ error: "Este celular está BLOQUEADO. Procure o administrador." }, 403);

    const email = `${cel.usuario}@${DOMINIO}`;

    // 2. Conta interna: cria na 1ª vez (senha aleatória que ninguém usa).
    if (!cel.usuario_id) {
      const { error: e2 } = await admin.auth.admin.createUser({
        email,
        password: senhaAleatoria(),
        email_confirm: true,
        user_metadata: { celular: true, dispositivo_id: cel.id },
      });
      // "já existe" (tentativa anterior que caiu no meio) segue: o generateLink abaixo devolve o id.
      if (e2 && !/already|registered|exists/i.test(e2.message)) throw e2;
    }

    // 3. Link de entrada de uso único -> o celular troca por uma sessão.
    const { data: link, error: e3 } = await admin.auth.admin.generateLink({ type: "magiclink", email });
    if (e3) throw e3;

    // 4. Mantém nome/perfil/ativo da conta igual ao celular.
    const { error: e4 } = await admin.rpc("_gaiola_conta_celular_vincular", { p_disp: cel.id, p_auth: link.user.id });
    if (e4) throw e4;

    return resposta({ token_hash: link.properties.hashed_token, setor: cel.setor, apelido: cel.apelido });
  } catch (e) {
    console.error(e);
    return resposta({ error: "Não consegui entrar com este celular. Tente de novo." }, 500);
  }
});
