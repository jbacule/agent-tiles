// MCP over Streamable HTTP, JSON responses only (no SSE): what POST /mcp does with a request body.
//
// initialize, ping and tools/list are answered here from the copy of the Mac's tool list the gateway keeps, so
// Claude Duet can add the connector and list tools while the Mac is asleep. Everything else goes to the Mac.
// No Cloudflare imports, so `node --test` can run it.

export const SERVER_NAME = "agent-tiles";
export const PROTOCOL_VERSIONS = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];

const FALLBACK_INSTRUCTIONS =
  "Agent Tiles runs Claude Code on its owner's Mac. The Mac hasn't connected to this gateway yet, so no tools are listed. " +
  "Open Agent Tiles › Settings › Claude Duet on the Mac and pair it.";

/**
 * @param {string} body  The POST body.
 * @param {{ cache: { tools?: any[], instructions?: string, version?: string } | null,
 *           forward: (line: string) => Promise<string | null | undefined>,
 *           online: boolean }} ctx
 *   `forward` sends one JSON-RPC line to the Mac and resolves with its reply line (null for none), or rejects
 *   with an Error whose `code` is "mac_offline" or "timeout".
 * @returns {Promise<{ status: number, body?: string }>}
 */
export async function handleMcpBody(body, ctx) {
  let parsed;
  try {
    parsed = JSON.parse(body);
  } catch {
    return json(400, rpcError(null, -32700, "Parse error"));
  }
  const batch = Array.isArray(parsed);
  const messages = batch ? parsed : [parsed];
  if (messages.length === 0 || messages.length > 50) return json(400, rpcError(null, -32600, "Invalid request"));

  const replies = [];
  for (const message of messages) {
    const reply = await handleMessage(message, ctx);
    if (reply) replies.push(reply);
  }
  if (replies.length === 0) return { status: 202 };
  return json(200, batch ? replies : replies[0]);
}

async function handleMessage(message, ctx) {
  if (!message || typeof message !== "object" || message.jsonrpc !== "2.0") {
    return rpcError(message?.id ?? null, -32600, "Invalid request");
  }
  // Notifications (no id) and responses to server requests need no answer.
  if (message.id === undefined || message.id === null || typeof message.method !== "string") return null;
  const { id, method } = message;
  const params = message.params && typeof message.params === "object" ? message.params : {};

  switch (method) {
    case "initialize": {
      const requested = typeof params.protocolVersion === "string" ? params.protocolVersion : "";
      return rpcResult(id, {
        protocolVersion: PROTOCOL_VERSIONS.includes(requested) ? requested : PROTOCOL_VERSIONS[1],
        capabilities: { tools: { listChanged: false } },
        serverInfo: { name: SERVER_NAME, title: "Agent Tiles", version: ctx.cache?.version || "0" },
        instructions: ctx.cache?.instructions || FALLBACK_INSTRUCTIONS,
      });
    }
    case "ping":
      return rpcResult(id, {});
    case "tools/list":
      return rpcResult(id, { tools: Array.isArray(ctx.cache?.tools) ? ctx.cache.tools : [] });
    case "tools/call":
      return forwardCall(message, ctx, true);
    default:
      if (method.startsWith("notifications/")) return null;
      if (method === "resources/list") return rpcResult(id, { resources: [] });
      if (method === "prompts/list") return rpcResult(id, { prompts: [] });
      return forwardCall(message, ctx, false);
  }
}

async function forwardCall(message, ctx, isToolCall) {
  const { id } = message;
  const offline = (text) =>
    isToolCall ? rpcResult(id, toolError(text)) : rpcError(id, -32001, text);
  if (!ctx.online) {
    return offline("mac_offline: Agent Tiles isn't connected right now (the Mac may be asleep or offline). Try again later.");
  }
  try {
    const line = await ctx.forward(JSON.stringify(message));
    if (!line) return rpcError(id, -32603, "The Mac sent no reply.");
    const reply = JSON.parse(line);
    // Keep the caller's id even if the Mac echoed something else.
    return { ...reply, id };
  } catch (error) {
    if (error?.code === "timeout") {
      return offline("mac_offline: Agent Tiles didn't answer in time. The task may still be running; check with list_tasks.");
    }
    if (error?.code === "mac_offline") {
      return offline("mac_offline: Agent Tiles disconnected. Try again in a moment.");
    }
    return rpcError(id, -32603, "The gateway couldn't reach the Mac.");
  }
}

export function toolError(text) {
  return { content: [{ type: "text", text }], isError: true };
}

export function rpcResult(id, result) {
  return { jsonrpc: "2.0", id, result };
}

export function rpcError(id, code, message) {
  return { jsonrpc: "2.0", id, error: { code, message } };
}

function json(status, object) {
  return { status, body: JSON.stringify(object) };
}

// ---- Small helpers shared by the Worker (also tested) ----

export async function sha256Hex(text) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export function bearer(request) {
  const header = request.headers.get("Authorization") || "";
  return header.startsWith("Bearer ") ? header.slice(7).trim() : "";
}

export function safeEqual(a, b) {
  if (typeof a !== "string" || typeof b !== "string" || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

/** Whether an IPv4 address is inside a CIDR range such as 160.79.104.0/21. */
export function inCidr(ip, cidr) {
  const [range, bitsText] = cidr.split("/");
  const bits = Number(bitsText);
  const toInt = (s) => {
    const parts = s.split(".").map(Number);
    if (parts.length !== 4 || parts.some((n) => !Number.isInteger(n) || n < 0 || n > 255)) return null;
    return ((parts[0] << 24) >>> 0) + (parts[1] << 16) + (parts[2] << 8) + parts[3];
  };
  const a = toInt(ip || "");
  const b = toInt(range);
  if (a === null || b === null || !(bits >= 0 && bits <= 32)) return false;
  const mask = bits === 0 ? 0 : (~0 << (32 - bits)) >>> 0;
  return (a & mask) >>> 0 === (b & mask) >>> 0;
}

/** Redirect URIs a dynamically registered client may use. */
export function allowedRedirect(uri, env) {
  const fixed = ["https://claude.ai/api/mcp/auth_callback", "https://claude.com/api/mcp/auth_callback"];
  const extra = (env.EXTRA_REDIRECT_URIS || "").split(",").map((s) => s.trim()).filter(Boolean);
  if (fixed.includes(uri) || extra.includes(uri)) return true;
  if (env.ALLOW_LOCALHOST_REDIRECTS === "1") {
    try {
      const u = new URL(uri);
      return u.protocol === "http:" && (u.hostname === "localhost" || u.hostname === "127.0.0.1");
    } catch {
      return false;
    }
  }
  return false;
}
