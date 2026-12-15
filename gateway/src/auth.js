// Sign-in for the gateway: a consent page, then GitHub, and only the owner's GitHub account gets a token.
//
//   GET  /authorize  validate the MCP client's request, show the consent page (or skip it when remembered)
//   POST /authorize  Allow or Deny; Allow continues to GitHub
//   GET  /callback   GitHub returns; check the GitHub user id against ALLOWED_GITHUB_ID, then finish

import { AuthorizationError, authorizationErrorRedirect } from "@cloudflare/workers-oauth-provider";

const REMEMBER_SUBJECT = "owner";

export async function handleAuth(request, env) {
  const url = new URL(request.url);
  try {
    if (url.pathname === "/authorize" && request.method === "GET") return await authorizeGet(request, env);
    if (url.pathname === "/authorize" && request.method === "POST") return await authorizePost(request, env);
    if (url.pathname === "/callback" && request.method === "GET") return await callback(request, env);
  } catch (error) {
    if (error instanceof AuthorizationError) {
      if (error.redirectTo) return Response.redirect(error.redirectTo, 302);
      return page(400, "Sign-in didn't work", escape(error.description || "The request expired or was opened in another browser. Start again from Claude."));
    }
    console.error("auth error", url.pathname, error?.name, error?.message);
    return page(500, "Something went wrong", `The gateway couldn't finish signing in (${escape(error?.name || "Error")}: ${escape(String(error?.message || "").slice(0, 160))}). Try again from Claude.`);
  }
  return null;
}

function remember(env) {
  return { secret: env.COOKIE_ENCRYPTION_KEY, subject: REMEMBER_SUBJECT };
}

async function authorizeGet(request, env) {
  const oauth = env.OAUTH_PROVIDER;
  const authRequest = await oauth.parseAuthRequest(request);
  const client = await oauth.lookupClient(authRequest.clientId);
  if (env.COOKIE_ENCRYPTION_KEY && (await oauth.isConsentRemembered(request, authRequest, remember(env)))) {
    return startGitHub(authRequest, env, new Headers());
  }
  const consent = await oauth.beginConsent(authRequest);
  const name = escape(client?.clientName || "An MCP client");
  const redirect = escape(authRequest.redirectUri || "");
  const body = `
    <p><strong>${name}</strong> wants to use Agent Tiles on your Mac: list your workspaces and projects, start Claude Code tasks
    on your Claude accounts, and read their status and summaries.</p>
    <p class="muted">It returns to <code>${redirect}</code>. Next you sign in with GitHub; only the gateway's owner can finish.</p>
    <form method="post" action="/authorize">
      <input type="hidden" name="handle" value="${escape(consent.handle)}">
      <label class="muted"><input type="checkbox" name="remember" value="1" checked> Remember this app for 30 days</label>
      <div class="row">
        <button name="action" value="deny" class="secondary">Deny</button>
        <button name="action" value="allow">Allow and Sign In with GitHub</button>
      </div>
    </form>`;
  const headers = new Headers(consent.headers);
  headers.set("content-type", "text/html; charset=utf-8");
  return new Response(html("Allow Access to Agent Tiles", body), { status: 200, headers });
}

async function authorizePost(request, env) {
  const oauth = env.OAUTH_PROVIDER;
  const form = await request.formData();
  const handle = String(form.get("handle") || "");
  if (form.get("action") !== "allow") {
    const denied = await oauth.denyConsent(request, handle);
    const headers = new Headers(denied.headers);
    headers.set("Location", denied.redirectTo);
    return new Response(null, { status: 302, headers });
  }
  const options = {};
  if (form.get("remember") === "1" && env.COOKIE_ENCRYPTION_KEY) options.remember = remember(env);
  const approved = await oauth.approveConsent(request, handle, options);
  return startGitHub(approved.request, env, approved.headers);
}

async function startGitHub(authRequest, env, headers) {
  const oauth = env.OAUTH_PROVIDER;
  const verifier = randomString(48);
  const upstream = await oauth.beginUpstream(authRequest, { data: { verifier }, headers });
  const github = new URL("https://github.com/login/oauth/authorize");
  github.searchParams.set("client_id", (env.GITHUB_CLIENT_ID || "").trim());
  github.searchParams.set("redirect_uri", `${gatewayOrigin(env)}/callback`);
  github.searchParams.set("scope", "read:user");
  github.searchParams.set("state", upstream.state);
  github.searchParams.set("code_challenge", await s256(verifier));
  github.searchParams.set("code_challenge_method", "S256");
  github.searchParams.set("allow_signup", "false");
  const out = new Headers(upstream.headers);
  out.set("Location", github.toString());
  return new Response(null, { status: 302, headers: out });
}

async function callback(request, env) {
  const oauth = env.OAUTH_PROVIDER;
  const { request: original, data, headers } = await oauth.finishUpstream(request);
  const params = new URL(request.url).searchParams;
  if (params.get("error") || !params.get("code")) {
    headers.set("Location", authorizationErrorRedirect(original, "access_denied"));
    return new Response(null, { status: 302, headers });
  }

  const tokenResponse = await fetch("https://github.com/login/oauth/access_token", {
    method: "POST",
    headers: { Accept: "application/json", "Content-Type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({
      client_id: (env.GITHUB_CLIENT_ID || "").trim(),
      client_secret: (env.GITHUB_CLIENT_SECRET || "").trim(),
      code: params.get("code"),
      redirect_uri: `${gatewayOrigin(env)}/callback`,
      code_verifier: data.verifier,
    }),
  });
  const token = await tokenResponse.json().catch(() => ({}));
  if (!token.access_token) {
    // GitHub's error code only (e.g. incorrect_client_credentials, bad_verification_code): never the code or secret.
    const reason = typeof token.error === "string" ? token.error.replace(/[^a-z_]/g, "") : `http_${tokenResponse.status}`;
    // Lengths only, to spot a mis-pasted value (an OAuth app's ID is 20 characters, its secret 40).
    console.warn("github token exchange failed", reason, token.error_description || "",
      `id=${(env.GITHUB_CLIENT_ID || "").trim().length} secret=${(env.GITHUB_CLIENT_SECRET || "").trim().length}`);
    return page(502, "GitHub sign-in failed", `GitHub didn't return a token (${escape(reason)}). Try again from Claude.`);
  }
  const userResponse = await fetch("https://api.github.com/user", {
    headers: { Authorization: `Bearer ${token.access_token}`, "User-Agent": "agent-tiles-gateway", Accept: "application/vnd.github+json" },
  });
  const user = await userResponse.json().catch(() => ({}));
  // The GitHub token was only needed to learn who signed in; it isn't kept.
  if (!user.id || String(user.id) !== String(env.ALLOWED_GITHUB_ID || "")) {
    console.warn("refused sign-in for GitHub user", user.id);
    return page(403, "Not allowed", "This gateway only signs in its owner's GitHub account.");
  }
  const { redirectTo } = await oauth.completeAuthorization({
    request: original,
    userId: String(user.id),
    metadata: { login: user.login },
    scope: original.scope,
    props: { githubId: String(user.id), login: user.login },
  });
  headers.set("Location", redirectTo);
  return new Response(null, { status: 302, headers });
}

// ---- helpers ----

export function gatewayOrigin(env) {
  return String(env.GATEWAY_URL || "").replace(/\/+$/, "");
}

function randomString(bytes) {
  const buf = new Uint8Array(bytes);
  crypto.getRandomValues(buf);
  return base64url(buf);
}

async function s256(text) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return base64url(new Uint8Array(digest));
}

function base64url(bytes) {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function escape(text) {
  return String(text).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
}

export function page(status, title, message) {
  return new Response(html(title, `<p>${message}</p>`), {
    status,
    headers: {
      "content-type": "text/html; charset=utf-8",
      "content-security-policy": "frame-ancestors 'none'",
      "x-frame-options": "DENY",
      "cache-control": "no-store",
    },
  });
}

function html(title, body) {
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>${escape(title)}</title>
<style>
  :root { color-scheme: dark; }
  body { margin: 0; min-height: 100vh; display: grid; place-items: center; background: #0e1014; color: #e6e8ec;
         font: 15px/1.5 -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; }
  main { max-width: 440px; padding: 28px; background: #16191f; border: 1px solid #262a33; border-radius: 12px; }
  h1 { font-size: 18px; margin: 0 0 12px; }
  .muted { color: #8b92a0; font-size: 13px; }
  code { font-size: 12px; color: #b9c0cc; word-break: break-all; }
  .row { display: flex; gap: 8px; justify-content: flex-end; margin-top: 18px; }
  button { font: inherit; font-size: 13px; padding: 7px 14px; border-radius: 7px; border: 1px solid #3a7bff; background: #3a7bff; color: #fff; cursor: pointer; }
  button.secondary { background: transparent; border-color: #343a45; color: #e6e8ec; }
</style></head><body><main><h1>${escape(title)}</h1>${body}</main></body></html>`;
}
