const { writeFileSync } = require("node:fs");
const { Server } = require("node:http");

const listen = Server.prototype.listen;

Server.prototype.listen = function (_port, host, callback) {
    this.once("listening", () => {
        process.send?.({ port: this.address().port });
        if (process.env.FOUNDRY_TEST_READY_FILE) writeFileSync(process.env.FOUNDRY_TEST_READY_FILE, "");
    });
    return listen.call(this, Number(process.env.FOUNDRY_TEST_PORT), host, callback);
};
