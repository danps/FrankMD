// PDF export helpers: prepare the rendered preview HTML for the server
// (PdfExportsController) and save the PDF it returns.

import { post } from "@rails/request.js"

// Absolute same-origin image URLs become root-relative paths ("/notes/...",
// "/images/preview/..."), which is what the server knows how to embed.
// External and relative URLs are left as they are; the server resolves
// relative ones against the note's folder.
export function prepareExportHtml(element, origin = window.location.origin) {
  if (!element) return ""
  for (const image of element.querySelectorAll("img[src]")) {
    const src = image.getAttribute("src")
    let url
    try {
      url = new URL(src)
    } catch {
      continue
    }
    if (url.origin === origin) image.setAttribute("src", url.pathname + url.search)
  }
  return element.innerHTML
}

// Reads the filename from a Content-Disposition header, preferring the
// RFC 5987 UTF-8 form (filename*=UTF-8''...) that Rails sends for accents.
export function filenameFromDisposition(header, fallback = "document.pdf") {
  if (!header) return fallback
  const extended = header.match(/filename\*=UTF-8''([^;]+)/i)
  if (extended) {
    try {
      return decodeURIComponent(extended[1].trim())
    } catch {
      // fall through to the plain form
    }
  }
  const plain = header.match(/filename="?([^";]+)"?/i)
  return plain ? plain[1].trim() : fallback
}

// Hugo page bundles are all named index.md; their folder is the real name.
export function pdfFilenameForPath(path) {
  const parts = (path || "").split("/")
  let name = parts.pop().replace(/\.md$/i, "")
  if (name === "index" && parts.length) name = parts.pop()
  return `${name || "document"}.pdf`
}

// Posts the HTML and returns { blob, filename }; throws with the server's
// (translated) error message when the export fails.
export async function requestPdf(path, html) {
  const response = await post("/pdf", { body: { path, html }, responseKind: "json" })
  if (!response.ok) {
    let message = null
    try {
      message = (await response.json)?.error
    } catch {
      // non-JSON error body
    }
    throw new Error(message || window.t("errors.pdf_export_failed"))
  }

  const raw = response.response
  const blob = await raw.blob()
  const filename = filenameFromDisposition(raw.headers.get("Content-Disposition"), pdfFilenameForPath(path))
  return { blob, filename }
}

export function downloadBlob(blob, filename) {
  const url = URL.createObjectURL(blob)
  const link = document.createElement("a")
  link.href = url
  link.download = filename
  link.hidden = true
  document.body.appendChild(link)
  link.click()
  link.remove()
  setTimeout(() => URL.revokeObjectURL(url), 1000)
}
