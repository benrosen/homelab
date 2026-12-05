import { Readable, Transform } from "node:stream";
import { access, link, readFile, rm } from "node:fs/promises";
import { basename, extname, join } from "node:path";
import { constants, createWriteStream } from "node:fs";

import { createServer } from "node:http";
import { pipeline } from "node:stream/promises";
import { randomUUID } from "node:crypto";

const port = 3000;
const downloadsDirectory = "/downloads";

type DownloadStatus = "connecting" | "downloading" | "completed" | "failed";

interface Download {
  id: string;
  url: string;
  filename: string;
  status: DownloadStatus;
  downloadedBytes: number;
  totalBytes: number | null;
  speed: number;
  error: string | null;
}

const downloads = new Map<string, Download>();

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
    return sanitizeFilename((plain[1] ?? plain[2]).trim());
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

async function download(item: Download) {
  const url = new URL(item.url);

  const temporary = join(downloadsDirectory, `${item.id}.part`);

  let speedTimer: ReturnType<typeof setInterval> | undefined;

  try {
    const response = await fetch(url);

    if (!response.ok || !response.body) {
      throw new Error(`HTTP ${response.status}`);
    }

    item.filename = getFilename(url, response);

    const contentLength = response.headers.get("content-length");

    const contentEncoding = response.headers.get("content-encoding");

    const length = Number(contentLength);

    item.totalBytes =
      contentLength !== null &&
      Number.isSafeInteger(length) &&
      length >= 0 &&
      (!contentEncoding || contentEncoding === "identity")
        ? length
        : null;

    item.status = "downloading";

    let lastTime = Date.now();
    let lastBytes = 0;

    speedTimer = setInterval(() => {
      const now = Date.now();
      const elapsed = (now - lastTime) / 1000;

      item.speed = (item.downloadedBytes - lastBytes) / elapsed;

      lastBytes = item.downloadedBytes;
      lastTime = now;
    }, 1000);

    const progress = new Transform({
      transform(chunk: Buffer, encoding, callback) {
        item.downloadedBytes += chunk.length;
        callback(null, chunk);
      },
    });

    await pipeline(
      Readable.fromWeb(response.body),
      progress,
      createWriteStream(temporary, { flags: "wx" }),
    );

    item.filename = await finalizeDownload(temporary, item.filename);

    item.status = "completed";
    item.totalBytes = item.downloadedBytes;

    console.log(`Completed: ${item.filename}`);
  } catch (error) {
    item.status = "failed";

    item.error = error instanceof Error ? error.message : String(error);

    console.error(`Failed: ${item.id}`, error);
  } finally {
    if (speedTimer !== undefined) {
      clearInterval(speedTimer);
    }

    item.speed = 0;

    await rm(temporary, { force: true }).catch(console.error);
  }
}

const server = createServer(async (req, res) => {
  try {
    if (req.method === "GET" && req.url === "/") {
      const html = await readFile(new URL("./index.html", import.meta.url));

      res.writeHead(200, {
        "Content-Type": "text/html; charset=utf-8",
        "Cache-Control": "no-store",
      });

      res.end(html);
      return;
    }

    if (req.method === "GET" && req.url === "/downloads") {
      res.writeHead(200, {
        "Content-Type": "application/json",
        "Cache-Control": "no-store",
      });

      res.end(JSON.stringify([...downloads.values()].reverse()));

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

      const item: Download = {
        id,
        url: url.href,
        filename: decode(basename(url.pathname)) || url.hostname,
        status: "connecting",
        downloadedBytes: 0,
        totalBytes: null,
        speed: 0,
        error: null,
      };

      downloads.set(id, item);

      void download(item);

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
