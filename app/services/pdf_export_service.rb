# frozen_string_literal: true

require "net/http"
require "securerandom"

# Turns a note's rendered preview HTML into a PDF through a Gotenberg-compatible
# render API (https://gotenberg.dev, route /forms/chromium/convert/html).
#
# The browser sends the HTML it already rendered for the preview, so the PDF
# matches what the user sees (wiki links, math, highlighted code). This service:
#   - strips anything executable or interactive from that HTML (the render API
#     runs it in Chromium, so it is treated as untrusted input);
#   - embeds the note's local images as files of the multipart request, since
#     the render API cannot reach FrankMD (and would not be logged in if it did);
#   - wraps it in a print stylesheet and posts it to the configured API.
#
# The render URL comes from the operator's configuration (PDF_RENDER_URL or
# .fed) and usually points at a private host, so EgressPolicy does not apply.
class PdfExportService
  class Error < StandardError; end
  class NotConfiguredError < Error; end
  class InvalidInputError < Error; end
  class RenderError < Error; end

  DEFAULT_ROUTE = "/forms/chromium/convert/html"
  MAX_HTML_BYTES = 5.megabytes
  MAX_ASSET_BYTES = 50.megabytes
  OPEN_TIMEOUT = 10

  # Paper sizes in inches (width, height), as the render API expects.
  PAPER_SIZES = {
    "A3" => [ 11.7, 16.54 ],
    "A4" => [ 8.27, 11.7 ],
    "A5" => [ 5.83, 8.27 ],
    "LETTER" => [ 8.5, 11 ],
    "LEGAL" => [ 8.5, 14 ]
  }.freeze
  MARGIN_INCHES = 0.6

  IMAGE_EXTENSIONS = %w[.png .jpg .jpeg .gif .webp .svg .bmp .avif].freeze
  REMOVED_ELEMENTS = %w[script style iframe frame frameset object embed applet base meta link form input button select textarea noscript template].freeze
  URL_ATTRIBUTES = %w[href src xlink:href action formaction poster].freeze

  STYLESHEET = Rails.root.join("lib", "pdf_export", "document.css")
  KATEX_STYLESHEET = Rails.root.join("app", "assets", "stylesheets", "katex.css")
  KATEX_FONTS = Rails.root.join("public", "fonts", "katex")

  def initialize(config: Config.new, notes_path: ENV.fetch("NOTES_PATH", Rails.root.join("notes")))
    @config = config
    @notes_path = Pathname.new(notes_path)
  end

  def configured?
    @config.get("pdf_render_url").present?
  end

  # Numeric date formats per locale (the app ships no Rails date formats).
  DATE_FORMATS = { "pt-BR" => "%d/%m/%Y", "pt-PT" => "%d/%m/%Y", "es" => "%d/%m/%Y" }.freeze
  DEFAULT_DATE_FORMAT = "%Y-%m-%d"

  # Returns the PDF as a binary String. `metadata` is the note's parsed front
  # matter (FrontMatter.parse); it becomes a header above the content.
  def render(note_path:, html:, title:, metadata: {})
    raise NotConfiguredError, "PDF export is not configured" unless configured?
    raise InvalidInputError, "Nothing to export" if html.blank?
    raise InvalidInputError, "Document too large" if html.bytesize > MAX_HTML_BYTES

    fragment = Nokogiri::HTML5.fragment(html)
    sanitize!(fragment)
    assets = embed_local_images!(fragment, note_path)
    assets.concat(katex_fonts) if fragment.at_css(".katex")

    header = metadata_header(metadata, skip_title: starts_with_heading?(fragment))
    document_title = metadata["title"].presence || title
    files = [ [ "index.html", document_html(fragment, document_title, header: header, math: assets.any? { |a| a[:font] }), "text/html" ] ]
    files.concat(assets.map { |asset| [ asset[:name], asset[:data], asset[:type] ] })

    post_to_render_api(files)
  end

  private

  # --- Sanitizing -----------------------------------------------------------

  def sanitize!(fragment)
    fragment.css("iframe").each { |frame| replace_embed_with_link(frame) }
    # Task list checkboxes would vanish with the other form controls; keep their state.
    fragment.css("input[type=checkbox]").each do |box|
      box.replace(Nokogiri::XML::Text.new(box.has_attribute?("checked") ? "☑ " : "☐ ", box.document))
    end
    fragment.css(REMOVED_ELEMENTS.join(",")).each(&:remove)

    fragment.traverse do |node|
      next unless node.element?

      node.attribute_nodes.each do |attr|
        name = attr.name.downcase
        if name.start_with?("on") || name == "srcset" || name == "loading" || name == "contenteditable"
          attr.remove
        elsif URL_ATTRIBUTES.include?(name) && unsafe_url?(attr.value)
          attr.remove
        end
      end
    end
  end

  # Video embeds become a link to the video, the only useful thing on paper.
  def replace_embed_with_link(frame)
    src = frame["src"].to_s
    container = frame.ancestors(".video-embed").first || frame
    if src.match?(%r{\Ahttps?://}i)
      link = Nokogiri::XML::Node.new("a", frame.document)
      link["href"] = src
      link.content = src
      paragraph = Nokogiri::XML::Node.new("p", frame.document)
      paragraph.add_child(link)
      container.replace(paragraph)
    else
      container.remove
    end
  end

  def unsafe_url?(value)
    normalized = value.to_s.gsub(/[\u0000- ]/, "").downcase
    normalized.start_with?("javascript:", "vbscript:", "file:") ||
      (normalized.start_with?("data:") && !normalized.start_with?("data:image/"))
  end

  # --- Local images ---------------------------------------------------------

  def embed_local_images!(fragment, note_path)
    assets = []
    total = 0

    fragment.css("img").each do |img|
      src = img["src"].to_s.strip
      next if src.empty? || src.start_with?("data:") || src.match?(%r{\Ahttps?://}i)

      file = resolve_local_image(src, note_path)
      if file.nil?
        replace_with_alt(img)
        next
      end

      data = File.binread(file)
      total += data.bytesize
      raise InvalidInputError, "Images too large" if total > MAX_ASSET_BYTES

      name = "asset-#{assets.size + 1}#{file.extname.downcase}"
      assets << { name: name, data: data, type: Rack::Mime.mime_type(file.extname, "application/octet-stream") }
      img["src"] = name
    end

    assets
  end

  # Accepts the same-origin paths the preview uses:
  #   /notes/<path>           files stored alongside notes
  #   /images/preview/<path>  the local images library (IMAGES_PATH)
  #   relative/path.png       relative to the note's folder
  def resolve_local_image(src, note_path)
    path = URI.decode_uri_component(src.split(/[?#]/, 2).first.to_s)

    candidate =
      if path.start_with?("/images/preview/")
        ImagesService.find_image(path.delete_prefix("/images/preview/"))
      elsif path.start_with?("/notes/")
        PathSafety.contain(@notes_path, path.delete_prefix("/notes/"))
      elsif !path.start_with?("/") && !path.match?(/\A[a-z][a-z0-9+.-]*:/i)
        note_dir = File.dirname(note_path.to_s)
        PathSafety.contain(@notes_path, note_dir == "." ? path : File.join(note_dir, path))
      end

    return nil unless candidate&.file?
    return nil unless IMAGE_EXTENSIONS.include?(candidate.extname.downcase)

    candidate
  rescue ArgumentError
    nil
  end

  def replace_with_alt(img)
    alt = img["alt"].to_s
    if alt.empty?
      img.remove
    else
      img.replace(Nokogiri::XML::Text.new("[#{alt}]", img.document))
    end
  end

  def katex_fonts
    Dir.glob(KATEX_FONTS.join("*.woff2")).sort.map do |font|
      { name: File.basename(font), data: File.binread(font), type: "font/woff2", font: true }
    end
  end

  # --- Document -------------------------------------------------------------

  def starts_with_heading?(fragment)
    first = fragment.children.find { |node| node.element? || (node.text? && node.text.strip.present?) }
    first&.element? && first.name == "h1"
  end

  # Title, description, date and tags from the front matter, since Hugo
  # notes usually keep the title out of the body.
  def metadata_header(metadata, skip_title:)
    return "" if metadata.blank?

    esc = ->(value) { ERB::Util.html_escape(value) }
    parts = []
    parts << %(<h1 class="note-title">#{esc.call(metadata["title"])}</h1>) if metadata["title"] && !skip_title
    description = metadata["description"] || metadata["summary"]
    parts << %(<p class="note-description">#{esc.call(description)}</p>) if description
    if metadata["date"]
      format = DATE_FORMATS.fetch(I18n.locale.to_s, DEFAULT_DATE_FORMAT)
      parts << %(<p class="note-date"><time datetime="#{metadata["date"].iso8601}">#{metadata["date"].strftime(format)}</time></p>)
    end
    terms = Array(metadata["categories"]).map { |c| %(<li class="note-category">#{esc.call(c)}</li>) } +
      Array(metadata["tags"]).map { |t| %(<li class="note-tag">##{esc.call(t)}</li>) }
    parts << %(<ul class="note-terms">#{terms.join}</ul>) if terms.any?
    return "" if parts.empty?

    %(<header class="note-meta">#{parts.join}</header>)
  end

  def document_html(fragment, title, header:, math:)
    css = File.read(STYLESHEET)
    if math && KATEX_STYLESHEET.exist?
      # The fonts travel with the request, next to index.html.
      css += "\n" + File.read(KATEX_STYLESHEET).gsub(%r{url\(/fonts/katex/}, "url(")
    end

    <<~HTML
      <!DOCTYPE html>
      <html lang="#{ERB::Util.html_escape(I18n.locale)}">
      <head>
      <meta charset="utf-8">
      <title>#{ERB::Util.html_escape(title)}</title>
      <style>#{css}</style>
      </head>
      <body>
      <article class="markdown-body">
      #{header}
      #{fragment.to_html}
      </article>
      </body>
      </html>
    HTML
  end

  # --- Render API -----------------------------------------------------------

  def endpoint
    uri = URI.parse(@config.get("pdf_render_url").to_s.strip)
    raise NotConfiguredError, "PDF render URL must be http or https" unless %w[http https].include?(uri.scheme)

    uri.path = DEFAULT_ROUTE if uri.path.blank? || uri.path == "/"
    uri
  rescue URI::InvalidURIError
    raise NotConfiguredError, "PDF render URL is invalid"
  end

  def form_fields
    width, height = PAPER_SIZES.fetch(@config.get("pdf_paper_size").to_s.upcase, PAPER_SIZES["A4"])
    {
      "paperWidth" => width,
      "paperHeight" => height,
      "marginTop" => MARGIN_INCHES,
      "marginBottom" => MARGIN_INCHES,
      "marginLeft" => MARGIN_INCHES,
      "marginRight" => MARGIN_INCHES,
      "printBackground" => true
    }
  end

  def multipart_body(boundary, files)
    body = +"".b
    form_fields.each do |name, value|
      body << "--#{boundary}\r\nContent-Disposition: form-data; name=\"#{name}\"\r\n\r\n#{value}\r\n".b
    end
    files.each do |name, data, type|
      body << "--#{boundary}\r\nContent-Disposition: form-data; name=\"files\"; filename=\"#{name}\"\r\n".b
      body << "Content-Type: #{type}\r\n\r\n".b
      body << data.to_s.b << "\r\n".b
    end
    body << "--#{boundary}--\r\n".b
  end

  def post_to_render_api(files)
    uri = endpoint
    request = Net::HTTP::Post.new(uri)
    username = @config.get("pdf_render_username")
    request.basic_auth(username, @config.get("pdf_render_password").to_s) if username.present?

    boundary = "----FrankMDPdf#{SecureRandom.hex(12)}"
    request["Content-Type"] = "multipart/form-data; boundary=#{boundary}"
    request.body = multipart_body(boundary, files)

    timeout = @config.get("pdf_render_timeout").to_i
    timeout = 60 unless timeout.positive?
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https",
                               open_timeout: OPEN_TIMEOUT, read_timeout: timeout, write_timeout: timeout) do |http|
      http.request(request)
    end

    unless response.is_a?(Net::HTTPSuccess)
      Rails.logger.error("[PdfExport] Render API returned #{response.code}: #{response.body.to_s.truncate(500)}")
      raise RenderError, "Render API returned #{response.code}"
    end

    response.body.to_s.b
  rescue SocketError, SystemCallError, Timeout::Error, IOError, OpenSSL::SSL::SSLError, Net::HTTPBadResponse => e
    Rails.logger.error("[PdfExport] Render API request failed: #{e.class}: #{e.message}")
    raise RenderError, "Render API unreachable"
  end
end
