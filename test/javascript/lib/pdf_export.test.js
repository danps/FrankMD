/**
 * @vitest-environment jsdom
 */
import { describe, it, expect, beforeEach, afterEach, vi } from "vitest"
import {
  prepareExportHtml,
  filenameFromDisposition,
  pdfFilenameForPath,
  requestPdf,
  downloadBlob
} from "../../../app/javascript/lib/pdf_export.js"

describe("prepareExportHtml", () => {
  const origin = "https://notes.example.com"

  function element(html) {
    const div = document.createElement("div")
    div.innerHTML = html
    return div
  }

  it("turns same-origin image URLs into root-relative paths", () => {
    const html = prepareExportHtml(element(`<img src="${origin}/notes/blog/a%20b.png?v=1" alt="x">`), origin)
    expect(html).toContain('src="/notes/blog/a%20b.png?v=1"')
  })

  it("keeps external, relative and data URLs untouched", () => {
    const html = prepareExportHtml(element(
      '<img src="https://cdn.example.org/x.png"><img src="pic.png"><img src="data:image/png;base64,AA==">'
    ), origin)
    expect(html).toContain('src="https://cdn.example.org/x.png"')
    expect(html).toContain('src="pic.png"')
    expect(html).toContain('src="data:image/png;base64,AA=="')
  })

  it("returns an empty string without an element", () => {
    expect(prepareExportHtml(null, origin)).toBe("")
  })
})

describe("filenameFromDisposition", () => {
  it("prefers the UTF-8 filename", () => {
    const header = "attachment; filename=\"Resolu__o.pdf\"; filename*=UTF-8''Resolu%C3%A7%C3%A3o.pdf"
    expect(filenameFromDisposition(header)).toBe("Resolução.pdf")
  })

  it("reads the plain filename", () => {
    expect(filenameFromDisposition('attachment; filename="note.pdf"')).toBe("note.pdf")
  })

  it("falls back without a header", () => {
    expect(filenameFromDisposition(null, "x.pdf")).toBe("x.pdf")
  })
})

describe("pdfFilenameForPath", () => {
  it("uses the note name", () => {
    expect(pdfFilenameForPath("blog/2026/post.md")).toBe("post.pdf")
    expect(pdfFilenameForPath("")).toBe("document.pdf")
  })

  it("names Hugo bundles after their folder", () => {
    expect(pdfFilenameForPath("blog/2026/12/15/meu-post/index.md")).toBe("meu-post.pdf")
    expect(pdfFilenameForPath("index.md")).toBe("index.pdf")
  })
})

describe("requestPdf", () => {
  beforeEach(() => {
    window.t = vi.fn(key => key)
  })

  afterEach(() => {
    vi.restoreAllMocks()
  })

  it("posts the note path and HTML and returns the PDF", async () => {
    const blob = new Blob(["%PDF"], { type: "application/pdf" })
    global.fetch = vi.fn().mockResolvedValue({
      ok: true,
      status: 200,
      blob: () => Promise.resolve(blob),
      headers: new Headers({ "Content-Disposition": 'attachment; filename="note.pdf"' })
    })

    const result = await requestPdf("folder/note.md", "<p>Hi</p>")

    expect(global.fetch).toHaveBeenCalledWith("/pdf", expect.objectContaining({ method: "POST" }))
    const body = JSON.parse(global.fetch.mock.calls[0][1].body)
    expect(body).toEqual({ path: "folder/note.md", html: "<p>Hi</p>" })
    expect(result).toEqual({ blob, filename: "note.pdf" })
  })

  it("throws the server's error message", async () => {
    global.fetch = vi.fn().mockResolvedValue({
      ok: false,
      status: 502,
      json: () => Promise.resolve({ error: "Render API down" })
    })

    await expect(requestPdf("note.md", "<p></p>")).rejects.toThrow("Render API down")
  })

  it("falls back to a generic error", async () => {
    global.fetch = vi.fn().mockResolvedValue({
      ok: false,
      status: 500,
      json: () => Promise.reject(new Error("not json"))
    })

    await expect(requestPdf("note.md", "<p></p>")).rejects.toThrow("errors.pdf_export_failed")
  })
})

describe("downloadBlob", () => {
  it("clicks a temporary download link", () => {
    URL.createObjectURL = vi.fn(() => "blob:fake")
    URL.revokeObjectURL = vi.fn()
    const click = vi.spyOn(HTMLAnchorElement.prototype, "click").mockImplementation(() => {})

    downloadBlob(new Blob(["x"]), "note.pdf")

    expect(click).toHaveBeenCalledTimes(1)
    expect(document.querySelector('a[download="note.pdf"]')).toBeNull()
    click.mockRestore()
  })
})
