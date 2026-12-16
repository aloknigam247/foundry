const { readFileSync } = require("node:fs");
const { createServer } = require("node:http");
const { join } = require("node:path");

const host = "127.0.0.1";
const missing = "No Foundry launch yet";
const port = 4317;
let lastStatus = missing;
const statusFile = join(__dirname, "tmp", "foundry_status.txt");

function respond(request, response) {
    response.setHeader("Cache-Control", "no-store");
    response.setHeader("Content-Type", "text/plain; charset=utf-8");
    if (request.method !== "GET" && request.method !== "HEAD") {
        return response.writeHead(405, { Allow: "GET, HEAD" }).end();
    }
    if (request.url !== "/") {
        return response.writeHead(404).end();
    }

    try {
        lastStatus = readFileSync(statusFile, "utf8").trim() || lastStatus;
    } catch (error) {
        if (error.code !== "ENOENT") {
            return response.writeHead(500).end(`Cannot read Foundry status: ${error.code}`);
        }
        lastStatus = missing;
    }
    response.end(lastStatus);
}

// CONNECT and unrecognized methods bypass Node's request handler.
function rejectMethod(socket) {
    socket.end("HTTP/1.1 405 Method Not Allowed\r\nAllow: GET, HEAD\r\nConnection: close\r\n\r\n");
}

const server = createServer(respond);
server.on("checkExpectation", respond);
server.on("clientError", (error, socket) => {
    if (!socket.writable) return;
    if (error.code === "HPE_INVALID_METHOD") return rejectMethod(socket);
    socket.end("HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n");
});
server.on("connect", (_, socket) => rejectMethod(socket));
server.on("error", error => {
    console.error(`Dashboard failed: ${error.message}`);
    process.exitCode = 1;
});
server.listen(port, host, () => console.log(`http://${host}:${port}/`));
