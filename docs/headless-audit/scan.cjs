// From the repository root: node docs/headless-audit/scan.cjs /tmp/routes.txt < /tmp/files.txt
const fs = require("node:fs");
const local = require("node:module").createRequire(
  process.cwd() + "/frontend/discourse/package.json"
);
const { parseSync } = local("@babel/core");
const tags = new (local("content-tag").Preprocessor)();
const read = (path) => fs.readFileSync(path, "utf8");
const files = read(0).trim().split("\n");
function save(file, rows) {
  fs.writeFileSync(
    __dirname + "/" + file + ".tsv",
    rows
      .map((row) => row.map((s) => String(s).replace(/\s+/g, " ")).join("\t"))
      .join("\n") + "\n"
  );
}
function normalize(s) {
  return (
    s
      .split(/[?#]/)[0]
      .replace(/\(\.:format\)|\.:format/g, "")
      .replace(/\.json$/, "")
      .replace(/\/$/, "") || "/"
  );
}
const docs = new Map();
for (const file of files.filter((f) =>
  /spec\/requests\/api\/.*_spec\.rb$/.test(f)
)) {
  let path;
  read(file)
    .split("\n")
    .forEach((line, i) => {
      const m = line.match(/^\s*path ["']([^"']+)["']/);
      if (m) path = normalize(m[1].replace(/\{[^}]+\}/g, ":param"));
      const op = line.match(
        /^\s+(get|put|patch|post|delete|head) ["'].*["'] do\s*$/
      );
      if (path && op)
        docs.set(op[1].toUpperCase() + " " + path, file + ":" + (i + 1));
    });
}
const routes = new Map();
const mounts = new Map([["application", ""]]);
let engine;
for (const line of read(process.argv[2]).split("\n")) {
  const group = line.match(/^Routes for (.+):$/);
  if (group) engine = group[1];
  const mount = line.match(/\s(\/\S*)\s+(\S+::\w*Engine)\s*$/);
  if (mount) mounts.set(mount[2], mount[1].replace(/\/$/, ""));
  const r = line.match(
    /\s(GET|HEAD|PUT|PATCH|POST|DELETE)\s+(\/\S*)\s+([\w/]+#\w+)/
  );
  if (!r || !mounts.has(engine) || /format: [":](md|rss|xml|ics)\b/.test(line))
    continue;
  const path = normalize(mounts.get(engine) + r[2]);
  for (const variant of new Set([
    path.replace(/\([^()]*\)/g, ""),
    path.replace(/[()]/g, ""),
  ])) {
    if (variant.includes("*") && !variant.endsWith("/find_by_slug")) continue;
    const key = r[1] + " " + normalize(variant).replace(/[:*]\w+/g, ":param");
    if (!routes.has(key)) routes.set(key, new Set());
    routes.get(key).add(r[3]);
  }
}
const calls = [
  [
    "area",
    "kind",
    "verb",
    "path or expression",
    "Rails candidate",
    "OpenAPI spec",
    "source",
  ],
];
const indirect = [["area", "kind", "expression", "source"]];
const sourceFiles = files.filter(
  (f) =>
    /^(frontend\/discourse\/(app|admin|float-kit|select-kit|dialog-holder|scripts|lib|pretty-text)\/|plugins\/[^/]+\/assets\/(javascripts|service-worker)\/|themes\/[^/]+\/javascripts\/)/.test(
      f
    ) &&
    /\.g?[jt]s$/.test(f) &&
    !/(\/(tests?|type-tests|vendor|fixtures)\/|\.d\.ts$)/.test(f)
);
let parsed = 0;
for (const file of sourceFiles) {
  const raw = read(file);
  if (
    !file.includes("/data/builders/") &&
    !/ajax|fetch|sendBeacon|\.open\(|Request\(|\.request\(|subscribe|[sS]tore|PreloadStore|\/uploads|new Collection|\.save\(|destroyRecord|\.json|\burl\s*:/.test(
      raw
    )
  )
    continue;
  const area = file.startsWith("frontend/")
    ? file.split("/")[2]
    : file.split("/")[1];
  let code = raw;
  if (/\.g[jt]s$/.test(file)) {
    for (const { range, type } of tags.parse(raw).reverse()) {
      const a = range.startUtf16Codepoint,
        b = range.endUtf16Codepoint;
      code =
        code.slice(0, a) +
        (type === "class-member" ? ";" : "0") +
        code.slice(a + 1, b).replace(/[^\n]/g, " ") +
        code.slice(b);
    }
  }
  const ast = parseSync(code, {
    filename: file,
    configFile: false,
    babelrc: false,
    parserOpts: {
      plugins: [
        "decorators-legacy",
        "typescript",
        "importAttributes",
        "explicitResourceManagement",
      ],
    },
  });
  parsed++;
  const text = (n) => (n ? raw.slice(n.start, n.end) : "");
  const prop = (obj, k) =>
    obj?.properties?.find((p) => p.key?.name === k || p.key?.value === k)
      ?.value;
  const base = raw.match(/get #basePath\(\)\s*\{\s*return "([^"]+)"/)?.[1];
  function pathOf(n) {
    if (n?.type === "StringLiteral") return n.value;
    if (n?.type === "TemplateLiteral") {
      let s = n.quasis[0].value.raw;
      n.expressions.forEach(
        (e, i) =>
          (s +=
            (text(e) === "this.#basePath" && base
              ? base
              : text(e) === "window.location.search"
                ? ""
                : (pathOf(e) ?? ":param")) + n.quasis[i + 1].value.raw)
      );
      return s;
    }
    if (n?.type === "BinaryExpression" && n.operator === "+")
      return (pathOf(n.left) ?? ":param") + (pathOf(n.right) ?? ":param");
    if (["userPath", "groupPath"].includes(n?.callee?.name)) {
      const root = n.callee.name === "userPath" ? "/u" : "/g";
      return n.arguments.length
        ? root + "/" + (pathOf(n.arguments[0]) ?? ":param")
        : root;
    }
    if (
      ["getURL", "applyQueryParams", "getAbsoluteURL"].includes(n?.callee?.name)
    )
      return pathOf(n.arguments[0]);
    return null;
  }
  function visit(n) {
    if (!n || typeof n !== "object") return;
    if (Array.isArray(n)) {
      n.forEach(visit);
      return;
    }
    if (!n.type) return;
    const at = file + ":" + n.loc.start.line;
    function record(kind, method, arg, prefix = "") {
      let url = pathOf(arg);
      if (url !== null) url = prefix + url;
      const candidate =
        url?.startsWith("/") && !url.startsWith("//") ? normalize(url) : null;
      const path =
        candidate &&
        candidate
          .split("/")
          .every((seg) => !seg.includes(":param") || seg === ":param")
          ? candidate
          : null;
      const key = method + " " + path;
      let match = routes.get(key);
      if (path && !match && method !== "?") {
        const parts = key.split("/");
        for (const [pattern, handlers] of routes) {
          const segments = pattern.split("/");
          if (
            segments.length === parts.length &&
            segments.every((v, i) => v === parts[i] || v === ":param")
          ) {
            match = new Set([...handlers].map((h) => "pattern " + h));
            break;
          }
        }
      }
      calls.push([
        area,
        kind,
        method,
        path || candidate || text(arg).slice(0, 145) || "?",
        method === "?"
          ? "dynamic verb"
          : path
            ? match
              ? [...match].join("|")
              : "unmatched"
            : "dynamic/external",
        docs.get(key) || "",
        at,
      ]);
    }
    if (
      ["CallExpression", "OptionalCallExpression", "NewExpression"].includes(
        n.type
      )
    ) {
      const name = text(n.callee),
        [first, second, third] = n.arguments;
      const other = (kind, arg = first) =>
        indirect.push([
          area,
          kind,
          name.slice(0, 96) + "(" + text(arg).slice(0, 105) + ")",
          at,
        ]);
      const wrapper = name.match(/^this\.#(get|post|delete|put)(?:Request)?$/);
      if (
        name === "query" &&
        file.includes("/data/builders/") &&
        prop(third, "namespace")?.value
      ) {
        record(
          "builder",
          "GET",
          first,
          "/" + prop(third, "namespace").value + "/"
        );
      } else if (
        [
          "ajax",
          "$.ajax",
          "fetch",
          "window.fetch",
          "globalThis.fetch",
        ].includes(name)
      ) {
        const obj = first?.type === "ObjectExpression" ? first : second;
        if (
          obj?.type === "Identifier" &&
          ["opts", "request", "args"].includes(obj.name)
        ) {
          const declaration = raw
            .slice(0, n.start)
            .split("const " + obj.name)
            .at(-1);
          const verb = declaration.match(
            /^[^;]{0,100}?=\s*\{\s*(?:type|method):\s*["'](GET|PUT|POST|PATCH|DELETE)["']/
          )?.[1];
          if (verb && !/\.(type|method)\s*=/.test(declaration)) {
            record(name, verb, first);
            return;
          }
        }
        const method = prop(obj, "method") || prop(obj, "type");
        const verb = method
          ? method.value?.toUpperCase?.() || "?"
          : text(obj?.callee) === "this.getPayload"
            ? obj.arguments[0].value
            : obj &&
                (obj.type !== "ObjectExpression" ||
                  obj.properties.some((p) => p.type === "SpreadElement"))
              ? "?"
              : "GET";
        record(name, verb, prop(first, "url") || first);
      } else if (wrapper && base)
        record("wrapper", wrapper[1].toUpperCase(), first, base);
      else if (name.endsWith(".sendBeacon")) record("beacon", "POST", first);
      else if (name === "xhr.open") record("xhr", first.value || "?", second);
      else if (name === "Collection" && base)
        record("collection", "GET", first);
      else if (
        file.includes("/data/builders/") &&
        /^(readOne|readMany|createOne|updateOne|deleteOne)$/.test(name)
      ) {
        const verb =
          { createOne: "POST", updateOne: "PUT", deleteOne: "DELETE" }[name] ||
          "GET";
        const arg = third && ["PUT", "DELETE"].includes(verb) ? third : first;
        const assigned =
          arg?.type === "Identifier" &&
          raw
            .slice(0, n.start)
            .match(/const url = applyQueryParams\(\s*(["`][^"`]+["`])/g)
            ?.at(-1);
        if (assigned && arg.name === "url") {
          const value = assigned
            .split(/["`]/)[1]
            .replace(/\$\{[^}]*\}/g, ":param");
          record("builder", verb, { type: "StringLiteral", value });
        } else record("builder", verb, arg);
      } else if (/\b[mM]essageBus\.subscribe$/.test(name))
        other("subscription");
      else if (name.startsWith("PreloadStore.")) other("preload");
      else if (
        /\bstore\.(find|findAll|findFiltered|findRecord|query|destroyRecord|createRecord)$/.test(
          name
        )
      )
        other("store");
      else if (/\.request$/.test(name)) other("request");
      else if (/\.(save|destroyRecord)$/.test(name)) other("persistence");
    } else if (n.type === "ObjectExpression") {
      if (
        file.includes("/data/builders/") &&
        prop(n, "url") &&
        prop(n, "method") &&
        !file.endsWith("/helpers.ts")
      )
        record("builder", prop(n, "method").value, prop(n, "url"));
      if (prop(n, "endpoint") && file.includes("uppy"))
        record("upload", "POST", prop(n, "endpoint"));
    }
    for (const key of Object.keys(n))
      if (
        ![
          "loc",
          "extra",
          "leadingComments",
          "trailingComments",
          "innerComments",
        ].includes(key)
      )
        visit(n[key]);
  }
  visit(ast.program);
}
save("calls", calls);
const summary = [
  [
    "scope",
    "call sites",
    "unique normalized operations",
    "Rails candidates",
    "with rswag match",
    "without rswag match",
    "no Rails match",
    "unresolved sites",
  ],
];
for (const [scope, prefix] of [
  ["core", "frontend/discourse/"],
  ["admin", "frontend/discourse/admin/"],
  ["plugins", "plugins/"],
  ["themes", "themes/"],
  ["combined", ""],
]) {
  const subset = calls
    .slice(1)
    .filter(
      (row) =>
        row[6].startsWith(prefix) &&
        !(scope === "core" && row[6].startsWith("frontend/discourse/admin/"))
    );
  const known = subset.filter((row) => !row[4].startsWith("dynamic"));
  const distinct = [
    ...new Map(known.map((row) => [row[2] + " " + row[3], row])).values(),
  ];
  const routed = distinct.filter((row) => row[4] !== "unmatched");
  const documented = routed.filter((row) => row[5]);
  summary.push([
    scope,
    subset.length,
    distinct.length,
    routed.length,
    documented.length,
    routed.length - documented.length,
    distinct.length - routed.length,
    subset.length - known.length,
  ]);
}
save("summary", summary);
save("indirect", indirect);
save("openapi", [["operation", "source"], ...[...docs].sort()]);
console.log({
  files: sourceFiles.length,
  parsed,
  routes: routes.size,
  docs: docs.size,
  calls: calls.length - 1,
  indirect: indirect.length - 1,
});
