import { access, readFile, rename, rm } from "node:fs/promises";
import { basename, join } from "node:path";
import { constants, createWriteStream } from "node:fs";

import { Readable } from "node:stream";
import { createServer } from "node:http";
import { pipeline } from "node:stream/promises";
import { randomUUID } from "node:crypto";

const port = 3000;
const downloadsDirectory = "/downloads";

await access(downloadsDirectory, constants.R_OK | constants.W_OK);

async function download(url: URL, filename: string) {
  const destination = join(downloadsDirectory, filename);
  const temporary = `${destination}.part`;

  try {
    const response = await fetch(url);

    if (!response.ok || !response.body) {
      throw new Error(`HTTP ${response.status}`);
    }

    await pipeline(
      Readable.fromWeb(response.body),
      createWriteStream(temporary, { flags: "wx" }),
    );

    await rename(temporary, destination);

    console.log(`Completed: ${filename}`);
  } catch (error) {
    await rm(temporary, { force: true }).catch(console.error);
    console.error(`Failed: ${filename}`, error);
  }
}

const server = createServer(async (req, res) => {
  try {
    if (req.method === "GET" && req.url === "/") {
      const html = await readFile(new URL("./index.html", import.meta.url));

      res.writeHead(200, {
        "Content-Type": "text/html; charset=utf-8",
      });

      res.end(html);
      return;
    }

    if (req.method === "POST" && req.url === "/downloads") {
      if (req.headers["content-type"] !== "application/json") {
        res.writeHead(415);
        res.end("Expected JSON");
        return;
      }

      let body = "";

      for await (const chunk of req) {
        body += chunk;

        if (body.length > 16384) {
          res.writeHead(413);
          res.end("Request too large");
          return;
        }
      }

      let url: URL;

      try {
        const data = JSON.parse(body);
        url = new URL(data.url);

        if (!["http:", "https:"].includes(url.protocol)) {
          throw new Error("Unsupported protocol");
        }
      } catch {
        res.writeHead(400);
        res.end("Invalid URL");
        return;
      }

      const originalName = basename(url.pathname).replace(
        /[^a-zA-Z0-9._-]/g,
        "_",
      );

      const filename = `${randomUUID()}-${originalName || "download"}`;

      void download(url, filename);

      res.writeHead(202, {
        "Content-Type": "application/json",
      });

      res.end(JSON.stringify({ filename }));
      return;
    }

    res.writeHead(404);
    res.end("Not found");
  } catch (error) {
    console.error(error);
    res.writeHead(500);
    res.end("Internal server error");
  }
});

server.listen(port, "0.0.0.0", () => {
  console.log(`Downloader listening on port ${port}`);
});
