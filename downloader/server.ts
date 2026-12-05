import { access, link, readFile, rm } from "node:fs/promises";
import { basename, extname, join } from "node:path";
import { constants, createWriteStream } from "node:fs";

import { Readable } from "node:stream";
import { createServer } from "node:http";
import { pipeline } from "node:stream/promises";
import { randomUUID } from "node:crypto";

const port = 3000;
const downloadsDirectory = "/downloads";

await access(downloadsDirectory, constants.R_OK | constants.W_OK);

const extensions: Record<string, string> = {
  "text/html": ".html",
  "text/plain": ".txt",
  "text/csv": ".csv",
  "application/json": ".json",
  "application/pdf": ".pdf",
  "application/zip": ".zip",
  "application/x-zip-compressed": ".zip",
  "application/gzip": ".gz",
  "video/mp4": ".mp4",
  "video/webm": ".webm",
  "audio/mpeg": ".mp3",
  "audio/flac": ".flac",
  "image/jpeg": ".jpg",
  "image/png": ".png",
  "image/webp": ".webp",
  "image/gif": ".gif",
};

function decode(value: string): string {
  try {
    return decodeURIComponent(value);
  } catch {
    return value;
  }
}

function sanitizeFilename(value: string): string {
  let filename = value
    .replace(/[<>:"/\\|?*\u0000-\u001f]/g, "_")
    .replace(/^[.\s]+|[.\s]+$/g, "");

  while (Buffer.byteLength(filename) > 200) {
    filename = Array.from(filename).slice(0, -1).join("");
  }

  return filename || "download";
}

function getFilename(url: URL, response: Response): string {
  const disposition = response.headers.get("content-disposition") || "";

  const encoded = disposition.match(
    /(?:^|;)\s*filename\*\s*=\s*UTF-8'[^']*'([^;]+)/i,
  );

  const plain = disposition.match(
    /(?:^|;)\s*filename\s*=\s*(?:"([^"]*)"|([^;]+))/i,
  );

  if (encoded) {
    return sanitizeFilename(decode(encoded[1].trim()));
  }

  if (plain) {
    return sanitizeFilename((plain[1] || plain[2]).trim());
  }

  const contentType = (response.headers.get("content-type") || "")
    .split(";")[0]
    .trim()
    .toLowerCase();

  const extension = extensions[contentType] || "";

  const urlFilename = url.pathname.endsWith("/")
    ? ""
    : decode(basename(url.pathname));

  if (urlFilename) {
    return sanitizeFilename(
      urlFilename + (extname(urlFilename) ? "" : extension),
    );
  }

  return sanitizeFilename(url.hostname + extension);
}

async function finalizeDownload(
  temporary: string,
  filename: string,
): Promise<string> {
  const extension = extname(filename);
  const stem = basename(filename, extension);

  for (let i = 0; ; i++) {
    const candidate = i === 0 ? filename : `${stem} (${i})${extension}`;

    try {
      await link(temporary, join(downloadsDirectory, candidate));

      return candidate;
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== "EEXIST") {
        throw error;
      }
    }
  }
}

async function download(url: URL, id: string) {
  const temporary = join(downloadsDirectory, `${id}.part`);

  try {
    const response = await fetch(url);

    if (!response.ok || !response.body) {
      throw new Error(`HTTP ${response.status}`);
    }

    const filename = getFilename(url, response);

    await pipeline(
      Readable.fromWeb(response.body),
      createWriteStream(temporary, { flags: "wx" }),
    );

    const finalName = await finalizeDownload(temporary, filename);

    console.log(`Completed: ${finalName}`);
  } catch (error) {
    console.error(`Failed: ${url.href}`, error);
  } finally {
    await rm(temporary, { force: true }).catch(console.error);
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

      const id = randomUUID();

      void download(url, id);

      res.writeHead(202, {
        "Content-Type": "application/json",
      });

      res.end(JSON.stringify({ id }));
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
