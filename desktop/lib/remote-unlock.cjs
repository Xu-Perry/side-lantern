const net = require('node:net');

function probeScreenSharing({host = '127.0.0.1', port = 5900, timeoutMs = 250} = {}) {
  return new Promise(resolve => {
    let settled = false;
    const socket = net.createConnection({host, port});
    const finish = enabled => {
      if (settled) return;
      settled = true;
      socket.destroy();
      resolve(enabled);
    };
    socket.unref();
    socket.setTimeout(timeoutMs, () => finish(false));
    socket.once('connect', () => finish(true));
    socket.once('error', () => finish(false));
  });
}

module.exports = {probeScreenSharing};
