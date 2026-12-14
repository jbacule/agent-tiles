// Agent Tiles gateway: lets Claude Duet reach Agent Tiles on your Mac as a custom MCP connector.
//
//   POST /mcp                                  MCP (Streamable HTTP, JSON). OAuth bearer token required.
//   GET  /.well-known/oauth-protected-resource RFC 9728 metadata (served by the OAuth provider)
//   GET  /.well-known/oauth-authorization-server, POST /register, POST /token   OAuth (provider)
//   GET/POST /authorize, GET /callback         sign-in: consent page, then GitHub (auth.js)
//   WS   /mac                                  the Mac's outbound link (MacLink, maclink.js)
//
// Secrets (npx wrangler secret put …): GITHUB_CLIENT_ID, GITHUB_CLIENT_SECRET, ALLOWED_GITHUB_ID,
// COOKIE_ENCRYPTION_KEY, MAC_PAIRING_CODE. Var: GATEWAY_URL. KV: OAUTH_KV. See README.md.

import OAuthProvider from "@cloudflare/workers-oauth-provider";
import { gatewayOrigin, handleAuth, page } from "./auth.js";
import { allowedRedirect, inCidr } from "./mcp.js";

export { MacLink } from "./maclink.js";

const ANTHROPIC_EGRESS = ["160.79.104.0/21"];

function macLink(env) {
  return env.MAC_LINK.get(env.MAC_LINK.idFromName("mac"));
}

const apiHandler = {
  async fetch(request, env, ctx) {
    // Belt and braces: tokens are only ever issued to the owner, but check the identity on every call too.
    if (!ctx.props || String(ctx.props.githubId) !== String(env.ALLOWED_GITHUB_ID || "")) {
      return new Response("Forbidden", { status: 403 });
    }
    if (request.method !== "POST") {
      return new Response("Method not allowed: this server answers POST with JSON (no SSE stream).", {
        status: 405,
        headers: { Allow: "POST" },
      });
    }
    const body = await request.text();
    return macLink(env).fetch("https://mac-link/mcp", { method: "POST", body });
  },
};

const defaultHandler = {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname === "/" || url.pathname === "/health") {
      return new Response("Agent Tiles gateway\n", { headers: { "content-type": "text/plain" } });
    }
    const auth = await handleAuth(request, env);
    if (auth) return auth;
    return new Response("Not found", { status: 404 });
  },
};

let cached = { key: "", provider: null };

function provider(env) {
  const origin = gatewayOrigin(env);
  if (cached.key === origin && cached.provider) return cached.provider;
  const instance = new OAuthProvider({
    apiRoute: "/mcp",
    apiHandler,
    defaultHandler,
    authorizeEndpoint: "/authorize",
    tokenEndpoint: "/token",
    clientRegistrationEndpoint: "/register",
    scopesSupported: ["mcp", "offline_access"],
    accessTokenTTL: 3600,
    refreshTokenTTL: 90 * 24 * 3600,
    refreshTokenIdleTTL: 30 * 24 * 3600,
    resourceMetadata: {
      resource: `${origin}/mcp`,
      authorization_servers: [origin],
      resource_name: "Agent Tiles",
    },
    // Only Claude's callback (plus any you list) may receive a code, so a link to /authorize from another
    // registered app can't collect a token for your account.
    clientRegistrationCallback: ({ clientMetadata }) => {
      const uris = Array.isArray(clientMetadata.redirect_uris) ? clientMetadata.redirect_uris : [];
      if (uris.length === 0 || !uris.every((u) => typeof u === "string" && allowedRedirect(u, env))) {
        return { code: "invalid_redirect_uri", description: "This gateway only accepts Claude's connector callback." };
      }
    },
  });
  cached = { key: origin, provider: instance };
  return instance;
}

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    if (!gatewayOrigin(env).startsWith("https://") && !gatewayOrigin(env).startsWith("http://localhost")) {
      return page(500, "Gateway not configured", "Set GATEWAY_URL in wrangler.toml to this Worker's https address.");
    }
    if (url.pathname === "/mac") {
      return macLink(env).fetch(request);
    }
    // Optional extra wall: only Anthropic's egress may call /mcp and /token.
    if (env.ANTHROPIC_ONLY === "1" && (url.pathname === "/mcp" || url.pathname === "/token")) {
      const ip = request.headers.get("CF-Connecting-IP") || "";
      if (!ANTHROPIC_EGRESS.some((cidr) => inCidr(ip, cidr))) return new Response("Forbidden", { status: 403 });
    }
    return provider(env).fetch(request, env, ctx);
  },
};
