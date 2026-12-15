# frozen_string_literal: true

require "yaml"

class PdfExportService
  # Reads the fields worth printing from a note's Hugo-style front matter:
  # YAML between "---" lines or TOML between "+++" lines. Hugo builds the
  # page title from it, so notes often have no "# Title" in the body.
  module FrontMatter
    FIELDS = %w[title description summary date tags categories].freeze

    module_function

    # Returns a Hash with string keys among FIELDS (empty when there is none).
    def parse(content)
      text = content.to_s
      if (match = text.match(/\A---[ \t]*\r?\n(.*?)\r?\n---[ \t]*(?:\r?\n|\z)/m))
        from_yaml(match[1])
      elsif (match = text.match(/\A\+\+\+[ \t]*\r?\n(.*?)\r?\n\+\+\+[ \t]*(?:\r?\n|\z)/m))
        from_toml(match[1])
      else
        {}
      end
    end

    def from_yaml(source)
      data = YAML.safe_load(source, permitted_classes: [ Date, Time ], aliases: false)
      return {} unless data.is_a?(Hash)

      normalize(data)
    rescue Psych::Exception
      {}
    end

    # Hugo's TOML front matter is flat in practice; read only simple
    # `key = "string"`, `key = [ "a", "b" ]` and `key = 2026-01-01T...` lines.
    def from_toml(source)
      data = {}
      source.each_line do |line|
        next unless (match = line.match(/\A\s*(\w+)\s*=\s*(.+?)\s*\z/))

        key, value = match[1], match[2]
        data[key] =
          if value.start_with?("[")
            value.scan(/"((?:[^"\\]|\\.)*)"|'([^']*)'/).map { |double, single| double || single }
          elsif (quoted = value.match(/\A"((?:[^"\\]|\\.)*)"|\A'([^']*)'/))
            quoted[1] || quoted[2]
          else
            value
          end
      end
      normalize(data)
    end

    def normalize(data)
      data.each_with_object({}) do |(key, value), result|
        key = key.to_s.downcase
        next unless FIELDS.include?(key)

        case key
        when "tags", "categories"
          list = Array(value).flatten.map { |item| item.to_s.strip }.reject(&:empty?)
          result[key] = list if list.any?
        when "date"
          date = to_date(value)
          result[key] = date if date
        else
          text = value.to_s.strip
          result[key] = text unless text.empty?
        end
      end
    end

    def to_date(value)
      case value
      when Time, DateTime then value.to_date
      when Date then value
      else Date.parse(value.to_s)
      end
    rescue ArgumentError, TypeError
      nil
    end
  end
end
