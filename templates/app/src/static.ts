import { readFile } from "node:fs/promises";
import { join, extname } from "node:path";
const types: Record<string, string> = { ".html": "text/html", ".js": "text/javascript", ".css": "text/css" };
export default async function fastifyStatic(app: any) {
  app.get("/*", async (req: any, reply: any) => {
    const path = req.url === "/" ? "/index.html" : req.url.split("?")[0];
    try {
      const body = await readFile(join(process.cwd(), "dist-web", path));
      return reply.type(types[extname(path)] ?? "application/octet-stream").send(body);
    } catch {
      const body = await readFile(join(process.cwd(), "dist-web", "index.html"));
      return reply.type("text/html").send(body);
    }
  });
}
