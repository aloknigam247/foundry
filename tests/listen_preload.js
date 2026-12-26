const { Server } = require("node:http");

const listen = Server.prototype.listen;

Server.prototype.listen = function (_port, host, callback) {
    this.once("listening", () => process.send({ port: this.address().port }));
    return listen.call(this, Number(process.env.FOUNDRY_TEST_PORT), host, callback);
};

// Exiting explicitly lets V8 write coverage; unref keeps a failed listen from hanging on the open channel.
process.on("message", message => message === "exit" && process.exit());
process.channel.unref();
