// MacLink: the one Durable Object that holds the Mac's WebSocket (modeled on crewbase-mac/relay's Room).
//
//   WS  /mac   Authorization: Bearer <mac secret>, X-Pairing-Code: <code> when pairing
//   POST /mcp  (internal, after OAuth) one MCP request body; forwarded to the Mac as {t:"rpc", id, line}
//
// The first connection must carry the pairing code (the MAC_PAIRING_CODE secret); it stores the SHA-256 of the Mac
// secret. Later connections must present the same secret. Pairing again with the code replaces it.

import { bearer, handleMcpBody, safeEqual, sha256Hex } from "./mcp.js";

const RPC_TIMEOUT_MS = 28_000; // wait_for_task waits up to 20 s on the Mac
const MAX_FRAME = 4 * 1024 * 1024;
const MAX_PAIRING_FAILURES = 10; // per hour

export class MacLink {
  constructor(state, env) {
    this.state = state;
    this.env = env;
    this.storage = state.storage;
    /** @type {Map<string, {resolve: Function, reject: Function, timer: any}>} */
    this.pending = new Map();
  }

  async fetch(request) {
    const url = new URL(request.url);
    if (url.pathname === "/mac") return this.connectMac(request);
    if (url.pathname === "/mcp") return this.mcp(request);
    if (url.pathname === "/status") {
      return Response.json({ online: this.macSocket() !== null, paired: !!(await this.storage.get("macHash")) });
    }
    return new Response("Not found", { status: 404 });
  }

  macSocket() {
    const sockets = this.state.getWebSockets("mac");
    return sockets.length > 0 ? sockets[sockets.length - 1] : null;
  }

  async connectMac(request) {
    if (request.headers.get("Upgrade") !== "websocket") {
      return new Response("Expected a WebSocket", { status: 426 });
    }
    const secret = bearer(request);
    if (secret.length < 32) return new Response("Missing secret", { status: 401 });
    const hash = await sha256Hex(secret);
    const stored = await this.storage.get("macHash");
    const code = request.headers.get("X-Pairing-Code") || "";

    if (code) {
      if (!(await this.pairingAllowed())) return new Response("Too many pairing attempts", { status: 429 });
      const expected = this.env.MAC_PAIRING_CODE || "";
      const ok = expected.length >= 12 && safeEqual(await sha256Hex(code), await sha256Hex(expected));
      if (!ok) {
        await this.notePairingFailure();
        return new Response("Wrong pairing code", { status: 401 });
      }
      await this.storage.put("macHash", hash);
    } else if (!stored) {
      return new Response("Not paired: connect once with the pairing code", { status: 401 });
    } else if (!safeEqual(stored, hash)) {
      return new Response("Wrong secret", { status: 403 });
    }

    for (const old of this.state.getWebSockets("mac")) {
      try {
        old.close(4001, "Replaced by a new connection");
      } catch {}
    }
    const pair = new WebSocketPair();
    const [client, server] = Object.values(pair);
    this.state.acceptWebSocket(server, ["mac"]);
    server.send(JSON.stringify({ t: "welcome" }));
    return new Response(null, { status: 101, webSocket: client });
  }

  async pairingAllowed() {
    const f = (await this.storage.get("pairingFailures")) || { count: 0, since: Date.now() };
    if (Date.now() - f.since > 3600_000) return true;
    return f.count < MAX_PAIRING_FAILURES;
  }

  async notePairingFailure() {
    let f = (await this.storage.get("pairingFailures")) || { count: 0, since: Date.now() };
    if (Date.now() - f.since > 3600_000) f = { count: 0, since: Date.now() };
    f.count += 1;
    await this.storage.put("pairingFailures", f);
  }

  async webSocketMessage(ws, message) {
    if (typeof message !== "string" || message.length > MAX_FRAME) return;
    let frame;
    try {
      frame = JSON.parse(message);
    } catch {
      return;
    }
    if (frame.t === "hello") {
      if (!Array.isArray(frame.tools)) return;
      await this.storage.put("cache", {
        tools: frame.tools,
        instructions: typeof frame.instructions === "string" ? frame.instructions.slice(0, 4000) : "",
        version: typeof frame.version === "string" ? frame.version.slice(0, 40) : "0",
        at: Date.now(),
      });
    } else if (frame.t === "rpc_result" && typeof frame.id === "string") {
      const waiting = this.pending.get(frame.id);
      if (!waiting) return;
      this.pending.delete(frame.id);
      clearTimeout(waiting.timer);
      waiting.resolve(typeof frame.line === "string" ? frame.line : null);
    }
  }

  async webSocketClose(ws, code, reason) {
    try {
      ws.close(code, reason);
    } catch {}
    this.failPending("mac_offline");
  }

  async webSocketError() {
    this.failPending("mac_offline");
  }

  failPending(code) {
    if (this.macSocket()) return;
    for (const [id, waiting] of this.pending) {
      clearTimeout(waiting.timer);
      const error = new Error(code);
      error.code = code;
      waiting.reject(error);
      this.pending.delete(id);
    }
  }

  forward(line) {
    const ws = this.macSocket();
    if (!ws) {
      const error = new Error("mac_offline");
      error.code = "mac_offline";
      return Promise.reject(error);
    }
    const id = crypto.randomUUID();
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        const error = new Error("timeout");
        error.code = "timeout";
        reject(error);
      }, RPC_TIMEOUT_MS);
      this.pending.set(id, { resolve, reject, timer });
      try {
        ws.send(JSON.stringify({ t: "rpc", id, line }));
      } catch {
        clearTimeout(timer);
        this.pending.delete(id);
        const error = new Error("mac_offline");
        error.code = "mac_offline";
        reject(error);
      }
    });
  }

  async mcp(request) {
    const body = await request.text();
    if (body.length > 1024 * 1024) return new Response("Request too large", { status: 413 });
    const cache = (await this.storage.get("cache")) || null;
    const result = await handleMcpBody(body, {
      cache,
      online: this.macSocket() !== null,
      forward: (line) => this.forward(line),
    });
    if (!result.body) return new Response(null, { status: result.status });
    return new Response(result.body, {
      status: result.status,
      headers: { "content-type": "application/json", "cache-control": "no-store" },
    });
  }
}
