import { access, constants, readFile } from "node:fs/promises";

import { createServer } from "node:http";

const port = 3000;
const downloadsDirectory = "/downloads";

await access(downloadsDirectory, constants.R_OK | constants.W_OK);

const server = createServer(async (req, res) => {
  if (req.method === "GET" && req.url === "/") {
    const html = await readFile(new URL("./index.html", import.meta.url));

    res.writeHead(200, {
      "Content-Type": "text/html; charset=utf-8",
    });

    res.end(html);
    return;
  }

  res.writeHead(404);
  res.end("Not found");
});

server.listen(port, "0.0.0.0", () => {
  console.log(`Downloader listening on port ${port}`);
});
