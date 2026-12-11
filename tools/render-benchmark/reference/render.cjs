// Renders benchmark scenes with the Khronos glTF Sample Viewer engine in headless Chromium.
//
// Usage: node render.cjs <jobs.json>
//
// The jobs file, written by run.py, names the unpacked viewer and gl-matrix packages, the pinned
// environment and BRDF table, the rendering settings and one entry per scene: the model, its
// camera and the two images to write, the scene over black and over white, as binary PPM files.
// Prints `browser <version>`, then one line per scene: `ok <id> <seconds> <WebGL renderer>` or
// `error <id> <message>`.

"use strict";

const fs = require("node:fs");
const http = require("node:http");
const path = require("node:path");
const { chromium } = require("playwright");

const SCENES_PER_PAGE = 12;

const MIME_TYPES = {
    ".html": "text/html; charset=utf-8",
    ".js": "text/javascript; charset=utf-8",
    ".json": "application/json",
    ".gltf": "model/gltf+json",
    ".glb": "model/gltf-binary",
    ".bin": "application/octet-stream",
    ".wasm": "application/wasm",
    ".png": "image/png",
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".webp": "image/webp",
    ".ktx2": "image/ktx2",
    ".hdr": "application/octet-stream"
};

// Serves `index` at "/" and each mounted folder under its URL prefix, on the loopback interface.
function startServer(mounts, index) {
    const prefixes = Object.keys(mounts).sort((a, b) => b.length - a.length);
    const resolve = (pathname) => {
        if (pathname === "/") {
            return index;
        }
        const prefix = prefixes.find((candidate) => pathname.startsWith(candidate));
        if (prefix === undefined) {
            return undefined;
        }
        const root = mounts[prefix];
        const file = path.resolve(root, "." + pathname.slice(prefix.length - 1));
        return file.startsWith(root + path.sep) ? file : undefined;
    };
    const server = http.createServer((request, response) => {
        let file;
        try {
            file = resolve(decodeURIComponent(new URL(request.url, "http://x").pathname));
        } catch {
            file = undefined;
        }
        const info = file && fs.statSync(file, { throwIfNoEntry: false });
        if (!info?.isFile()) {
            response.writeHead(404).end();
            return;
        }
        response.writeHead(200, {
            "Content-Type": MIME_TYPES[path.extname(file).toLowerCase()] ?? "application/octet-stream",
            "Content-Length": info.size
        });
        fs.createReadStream(file).pipe(response);
    });
    return new Promise((done) => server.listen(0, "127.0.0.1", () => done(server)));
}

function withTimeout(promise, ms, what) {
    let timer;
    const timeout = new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Error(`${what} timed out after ${ms / 1000} s`)), ms);
    });
    return Promise.race([promise, timeout]).finally(() => clearTimeout(timer));
}

function writePpm(file, width, height, base64) {
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, Buffer.concat([Buffer.from(`P6\n${width} ${height}\n255\n`, "ascii"), Buffer.from(base64, "base64")]));
}

async function main() {
    const plan = JSON.parse(fs.readFileSync(process.argv[2], "utf8"));
    const server = await startServer(
        {
            "/dist/": path.join(plan.viewer, "dist"),
            "/libs/": path.join(plan.viewer, "dist", "libs"),
            "/node_modules/gl-matrix/": plan.glMatrix,
            "/assets/images/": plan.images,
            "/environment/": path.dirname(plan.environment),
            "/corpus/": plan.corpus
        },
        path.join(__dirname, "page.html")
    );
    const url = `http://127.0.0.1:${server.address().port}`;
    // Without a GPU, Chromium runs WebGL 2 on SwiftShader, its CPU implementation.
    const browser = await chromium.launch({
        args: ["--ignore-gpu-blocklist", "--enable-unsafe-swiftshader", "--use-angle=swiftshader"]
    });
    console.log(`browser ${browser.version()}`);
    try {
        const page = await browser.newPage({ viewport: { width: plan.width, height: plan.height }, deviceScaleFactor: 1 });
        let consoleErrors = [];
        page.on("console", (message) => {
            if (message.type() === "error") {
                consoleErrors.push(message.text());
            }
        });
        page.on("pageerror", (error) => consoleErrors.push(error.message));
        const setup = {
            width: plan.width,
            height: plan.height,
            settings: plan.settings,
            environment: `/environment/${encodeURIComponent(path.basename(plan.environment))}`
        };
        // One page renders several scenes: its first frame prefilters the environment and compiles
        // the shaders, which costs about a minute on SwiftShader. A new page every `SCENES_PER_PAGE`
        // scenes, and after a failure, releases the WebGL memory of the scenes it rendered.
        let pageScenes = SCENES_PER_PAGE;
        for (const job of plan.jobs) {
            consoleErrors = [];
            const scene = { model: `/corpus/${job.model.split("/").map(encodeURIComponent).join("/")}`, camera: job.camera };
            const started = performance.now();
            try {
                if (pageScenes >= SCENES_PER_PAGE) {
                    await page.goto("about:blank");
                    await page.goto(`${url}/#${encodeURIComponent(JSON.stringify(setup))}`);
                    pageScenes = 0;
                }
                pageScenes++;
                const gpu = await withTimeout(page.evaluate(async () => (await window.bench).gpu), plan.timeout * 1000, "setup");
                await withTimeout(page.evaluate(async (s) => (await window.bench).load(s), scene), plan.timeout * 1000, "loading");
                for (const [file, color] of [[job.black, [0, 0, 0, 1]], [job.white, [1, 1, 1, 1]]]) {
                    const pixels = await withTimeout(page.evaluate(async (clear) => (await window.bench).render(clear), color),
                                                     plan.timeout * 1000, "rendering");
                    writePpm(file, plan.width, plan.height, pixels);
                }
                console.log(`ok ${job.id} ${((performance.now() - started) / 1000).toFixed(1)} ${gpu.replace(/\s+/g, " ")}`);
            } catch (error) {
                pageScenes = SCENES_PER_PAGE;
                const reason = [error.message.split("\n")[0], ...consoleErrors.slice(0, 3)].join(" | ");
                console.log(`error ${job.id} ${reason.replace(/\s+/g, " ")}`);
            }
        }
    } finally {
        await browser.close();
        server.close();
    }
}

main().catch((error) => {
    console.error(error.stack ?? String(error));
    process.exit(1);
});
