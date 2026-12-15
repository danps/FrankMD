# frozen_string_literal: true

require "test_helper"

class PdfExportServiceTest < ActiveSupport::TestCase
  RENDER_URL = "http://gotenberg.test:3000"
  ENDPOINT = "#{RENDER_URL}/forms/chromium/convert/html"

  def setup
    setup_test_notes_dir
    @config = stub("config")
    @config.stubs(:get).returns(nil)
    @config.stubs(:get).with("pdf_render_url").returns(RENDER_URL)
    @config.stubs(:get).with("pdf_render_timeout").returns(30)
    @config.stubs(:get).with("pdf_paper_size").returns("A4")
    @service = PdfExportService.new(config: @config, notes_path: @test_notes_dir)
    WebMock.disable_net_connect!
  end

  def teardown
    WebMock.allow_net_connect!
    teardown_test_notes_dir
  end

  def render(html, note_path: "note.md", metadata: {})
    @service.render(note_path: note_path, html: html, title: "note", metadata: metadata)
  end

  # Stubs the render API and returns a lambda that yields the multipart body
  # it received (as UTF-8, to compare with the HTML).
  def capture_request
    body = nil
    stub_request(:post, ENDPOINT).with { |request| body = request.body.dup.force_encoding("UTF-8").scrub; true }
      .to_return(status: 200, body: "%PDF-1.4 fake", headers: { "Content-Type" => "application/pdf" })
    -> { body }
  end

  def index_html(body)
    body[/filename="index.html".*?\r\n\r\n(.*?)\r\n--/m, 1]
  end

  test "posts the document to the render API and returns the PDF" do
    stub_request(:post, ENDPOINT).to_return(status: 200, body: "%PDF-1.4 fake")

    assert_equal "%PDF-1.4 fake", render("<h1>Hello</h1>")
    assert_requested :post, ENDPOINT do |request|
      request.headers["Content-Type"].start_with?("multipart/form-data") &&
        request.body.include?('filename="index.html"') &&
        request.body.include?("<h1>Hello</h1>") &&
        request.body.include?('name="paperWidth"')
    end
  end

  test "uses a URL with a path as the full endpoint" do
    @config.stubs(:get).with("pdf_render_url").returns("https://pdf.example.test/custom/route")
    stub_request(:post, "https://pdf.example.test/custom/route").to_return(status: 200, body: "%PDF")

    assert_equal "%PDF", render("<p>x</p>")
  end

  test "sends basic auth when a username is configured" do
    @config.stubs(:get).with("pdf_render_username").returns("user")
    @config.stubs(:get).with("pdf_render_password").returns("secret")
    stub_request(:post, ENDPOINT).with(basic_auth: %w[user secret]).to_return(status: 200, body: "%PDF")

    assert_equal "%PDF", render("<p>x</p>")
  end

  test "raises when not configured" do
    @config.stubs(:get).with("pdf_render_url").returns(nil)

    assert_raises(PdfExportService::NotConfiguredError) { render("<p>x</p>") }
  end

  test "rejects a render URL that is not http" do
    @config.stubs(:get).with("pdf_render_url").returns("ftp://gotenberg")

    assert_raises(PdfExportService::NotConfiguredError) { render("<p>x</p>") }
  end

  test "rejects empty HTML" do
    assert_raises(PdfExportService::InvalidInputError) { render("  ") }
  end

  test "raises a render error when the API fails" do
    stub_request(:post, ENDPOINT).to_return(status: 500, body: "boom")

    assert_raises(PdfExportService::RenderError) { render("<p>x</p>") }
  end

  test "raises a render error when the API is unreachable" do
    stub_request(:post, ENDPOINT).to_raise(Errno::ECONNREFUSED)

    assert_raises(PdfExportService::RenderError) { render("<p>x</p>") }
  end

  test "strips scripts, event handlers and javascript URLs" do
    body = capture_request
    render(%(<p onclick="alert(1)">Hi</p><script>alert(2)</script><a href="javascript:alert(3)">x</a><style>@import url(http://evil)</style>))

    html = index_html(body.call)
    assert_includes html, "<p>Hi</p>"
    refute_includes html, "onclick"
    refute_includes html, "alert(2)"
    refute_includes html, "javascript:"
    refute_includes html, "http://evil"
  end

  test "turns video embeds into links and keeps task list state" do
    body = capture_request
    render(%(<div class="video-embed"><iframe src="https://www.youtube.com/embed/abc"></iframe></div><ul><li><input type="checkbox" checked disabled> done</li><li><input type="checkbox" disabled> todo</li></ul>))

    html = index_html(body.call)
    refute_includes html, "<iframe"
    assert_includes html, %(<a href="https://www.youtube.com/embed/abc">)
    assert_includes html, "☑ "
    assert_includes html, "☐ "
  end

  test "embeds images stored next to the note" do
    create_test_note("blog/post/index.md")
    File.binwrite(@test_notes_dir.join("blog/post/diagram.png"), tiny_png)
    body = capture_request

    render(%(<img src="diagram.png" alt="d"><img src="/notes/blog/post/diagram.png" alt="d2">), note_path: "blog/post/index.md")

    sent = body.call
    html = index_html(sent)
    assert_includes html, %(src="asset-1.png")
    assert_includes html, %(src="asset-2.png")
    assert_includes sent, 'filename="asset-1.png"'
    assert_includes sent, 'filename="asset-2.png"'
  end

  test "decodes percent-encoded image paths" do
    create_test_note("my notes/a.md")
    File.binwrite(@test_notes_dir.join("my notes/pic one.png"), tiny_png)
    body = capture_request

    render(%(<img src="/notes/my%20notes/pic%20one.png">), note_path: "my notes/a.md")

    assert_includes index_html(body.call), %(src="asset-1.png")
  end

  test "does not embed files outside the notes folder or non-images" do
    create_test_note("a.md")
    File.write(@test_notes_dir.join("secret.txt"), "secret")
    body = capture_request

    render(%(<img src="../../etc/passwd" alt="p"><img src="/notes/secret.txt" alt="s"><img src="/up">), note_path: "a.md")

    sent = body.call
    html = index_html(sent)
    refute_includes sent, "asset-"
    refute_includes html, "<img"
    assert_includes html, "[p]"
    assert_includes html, "[s]"
  end

  test "leaves external images for the render API to fetch" do
    body = capture_request
    render(%(<img src="https://cdn.example.test/x.png">))

    assert_includes index_html(body.call), %(src="https://cdn.example.test/x.png")
  end

  test "sends KaTeX fonts only when the note has math" do
    body = capture_request
    render(%(<span class="katex">x</span>))
    assert_includes body.call, ".woff2"

    WebMock.reset!
    body = capture_request
    render(%(<p>no math</p>))
    refute_includes body.call, ".woff2"
  end

  test "prints the front matter as a header" do
    body = capture_request
    I18n.with_locale(:"pt-BR") do
      render("<p>Corpo</p>", metadata: {
        "title" => "Resolução <de> problemas", "description" => "Resumo",
        "date" => Date.new(2026, 12, 15), "tags" => %w[carreira gestao], "categories" => %w[artigos]
      })
    end

    html = index_html(body.call)
    assert_includes html, %(<h1 class="note-title">Resolução &lt;de&gt; problemas</h1>)
    assert_includes html, %(<p class="note-description">Resumo</p>)
    assert_includes html, ">15/12/2026</time>"
    assert_includes html, %(<li class="note-tag">#carreira</li>)
    assert_includes html, %(<li class="note-category">artigos</li>)
    assert_includes html, "<title>Resolução &lt;de&gt; problemas</title>"
  end

  test "does not repeat the title when the body starts with a heading" do
    body = capture_request
    render("<h1>Título no corpo</h1><p>x</p>", metadata: { "title" => "Título", "tags" => %w[a] })

    html = index_html(body.call)
    refute_includes html, %(class="note-title")
    assert_includes html, %(<li class="note-tag">#a</li>)
  end

  test "has no header without front matter" do
    body = capture_request
    render("<p>x</p>")

    refute_includes index_html(body.call), %(<header class="note-meta")
  end
end
