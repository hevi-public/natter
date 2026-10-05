# Vendored libraries

Third-party JavaScript and CSS that ships inside the display kit (ADR 0019
item 4). Nothing here is fetched at runtime; the canvas's content rule list
and CSP make a URL load fail rather than merely go unused (item 2(a)).

Vendored 2026-10-03 by Claude for natter#206 phase A. Each package was
downloaded from the npm registry tarball below and its SHA-512 checked
against the registry's `dist.integrity` before it was extracted; the files
were copied out unmodified. `checksums.json` (path → SHA-256) is the
machine-readable list, and `NatterCanvasTests/VendorChecksumTests` fails on
any mismatch and on any file under `vendor/` it does not list.

An update is one PR that changes the version, the files, this table,
`checksums.json` and the licence together (ADR 0019 item 4).

## Packages

| Package | Version | Licence | Tarball | Registry `dist.integrity` |
|---|---|---|---|---|
| `markdown-it` | 14.3.2 | MIT | `https://registry.npmjs.org/markdown-it/-/markdown-it-14.3.2.tgz` (457,032 bytes) | `sha512-sHHjZ5fJKlgrG4qns2YwVcdNep35h5fERrfkD2YNsb9UFk0UIHarbiTaHKVMlPuWAoiilyK8Fv/jAm11slsY7Q==` |
| `@highlightjs/cdn-assets` | 11.12.0 | BSD-3-Clause | `https://registry.npmjs.org/@highlightjs/cdn-assets/-/cdn-assets-11.12.0.tgz` (838,107 bytes) | `sha512-KvOKXODaiFmId9xaq3xc5xCL66wVLUuOngDbO9B/kewbFTqdGbn2nJxNhN3H5R1cgDTVj6R8vH0zgiNDEGjpDw==` |
| `d3` | 7.9.0 | ISC | `https://registry.npmjs.org/d3/-/d3-7.9.0.tgz` (233,671 bytes) | `sha512-e1U46jVP+w7Iut8Jt8ri1YsPOvFpg46k+K8TpCb0P+zjCkjkPnV7WzfDJzMHy1LnA+wj5pLT1wjO901gLXeEhA==` |

`markdown-it` 14.3.2 is the newest 14.x, which the registry tags
`v14-legacy`; `latest` was 15.0.2 on 2026-10-03. 14.x was the line asked
for; moving to 15 is an owner decision for a later PR.

## Files

| File | From (inside the tarball) | Bytes | SHA-256 |
|---|---|---|---|
| `markdown-it/markdown-it.min.js` | `package/dist/markdown-it.min.js` | 125,451 | `e32488403e2e565ac12a9669bfdf2b1b876eb0a5c84f8e0699884b562d18eb52` |
| `markdown-it/LICENSE` | `package/LICENSE` | 1,073 | `792c48c5a849a15fdf9e37e8bcf9e6d1dd13b32b46c642a748a0a46a9919d473` |
| `highlight.js/highlight.min.js` | `package/highlight.min.js` | 129,254 | `8ab71eb09c51f501e5e25157d9cff100e46cc29bcbfc744d0b746d451fca7f53` |
| `highlight.js/github.min.css` | `package/styles/github.min.css` | 1,309 | `3a9a5def8b9c311e5ae43abde85c63133185eed4f0d9f67fea4b00a8308cf066` |
| `highlight.js/github-dark.min.css` | `package/styles/github-dark.min.css` | 1,315 | `9f208d022102b1d0c7aebfecd8e42ca7997d5de636649d2b31ea63093d809019` |
| `highlight.js/LICENSE` | `package/LICENSE` | 1,514 | `6c081431591d9df696c82dc598fe1423765b8a299b200ed00b281afd0f64c490` |
| `d3/d3.min.js` | `package/dist/d3.min.js` | 279,706 | `f2094bbf6141b359722c4fe454eb6c4b0f0e42cc10cc7af921fc158fceb86539` |
| `d3/LICENSE` | `package/LICENSE` | 731 | `3e6849627f74ff73c257a3ae1efb574015d94fc1035c05ec3c15805165efcbc4` |

## Notes

- **highlight.js languages.** `highlight.min.js` is the package's prebuilt
  "common" bundle. It already contains every language the kit needs
  (swift, javascript, typescript, json, bash, python, diff, yaml, markdown,
  css, xml/html), plus the rest of that bundle: c, cpp, csharp, go,
  graphql, ini, java, kotlin, less, lua, makefile, objectivec, perl, php,
  php-template, plaintext, python-repl, r, ruby, rust, scss, shell, sql,
  vbnet and wasm (read from its `grmr_*` names, 2026-10-03). Trimming it
  would mean building highlight.js ourselves, and then the files would no
  longer be the registry's bytes, so no separate language files are
  vendored.
- **Under the canvas CSP (no `'unsafe-eval'`).** `d3.min.js` contains one
  `new Function` (d3-dsv's row-object converter, used by `d3.csvParse` and
  friends). Those parsers throw under the canvas policy; templates get
  their data as JSON over the bridge, so they do not need them. Neither
  `markdown-it.min.js` nor `highlight.min.js` contains `eval` or
  `new Function` (checked by grep, 2026-10-03).
