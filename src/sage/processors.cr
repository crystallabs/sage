require "markd"
require "crinja"
require "html"
require "sass"

module Sage
  module Processors
    class Markdown < Chain::Processor
      getter formatter : Tartrazine::Html?
      # Only its stylesheet is used, under `prefers-color-scheme: dark`.
      getter dark_formatter : Tartrazine::Html?

      def initialize(@options = Markd::Options.new, @formatter : Tartrazine::Html? = nil,
                     @dark_formatter : Tartrazine::Html? = nil)
      end

      def self.formatter(theme : String?, line_numbers : Bool) : Tartrazine::Html?
        return unless theme
        Tartrazine::Html.new(theme: Tartrazine.theme(theme), line_numbers: line_numbers, class_prefix: "hl-")
      rescue e : Exception
        raise Error.new("config: unknown highlight theme #{theme.inspect}", cause: e)
      end

      # Stylesheet for the highlighting theme, for templates to emit. The
      # dark theme's rules, if any, follow in a prefers-color-scheme block.
      def css : String
        light = @formatter.try(&.style_defs) || ""
        return light unless dark = @dark_formatter.try(&.style_defs)
        "#{light}\n@media (prefers-color-scheme: dark) {#{dark}}"
      end

      # Stylesheet for a theme by name, regardless of the configured ones.
      def self.css(theme : String) : String
        Tartrazine::Html.new(theme: Tartrazine.theme(theme), class_prefix: "hl-").style_defs
      rescue e : Exception
        raise Error.new("config: unknown highlight theme #{theme.inspect}", cause: e)
      end

      def ext : String
        "md"
      end

      def produces : String?
        "html"
      end

      def call(input : Bytes, ctx : Chain::Context) : Bytes
        call_text(input, ctx) { |s| add_heading_ids(Markd.to_html(s, @options, formatter: @formatter)) }
      end

      # Trailing `{#id}` in a heading, as in Hugo: `## Title {#id}`.
      EXPLICIT_ID = /\s*\{#([A-Za-z][\w:.-]*)\}\s*\z/

      # Give headings an id (as Hugo does) so that they can be linked and
      # listed in a table of contents. The id is the heading's own `{#id}`
      # when it has one, else derived from its text. Ids are made unique
      # within the page, and one that was asked for comes before one that
      # was derived. Html headings keep an `id` attribute they came with.
      private def add_heading_ids(html : String) : String
        asked = Set(String).new
        html.scan(Page::HEADING) do |m|
          own_id(m[2]?, m[3]).try { |id| asked << id }
        end
        used = Set(String).new
        last = {} of String => Int32
        html.gsub(Page::HEADING) do |heading|
          level, attrs, inner = $1, $2?, $3
          explicit = own_id(attrs, inner)
          if explicit && attrs.try(&.matches?(Page::ID))
            used << explicit
            next heading
          end
          inner = inner.sub(EXPLICIT_ID, "") if explicit
          base = explicit || Site.slugify(HTML.unescape(inner.gsub(/<[^>]*>/, "")))
          base = "heading" if base.empty?
          id = base
          while used.includes?(id) || (id != explicit && asked.includes?(id))
            n = last[base] = (last[base]? || 1) + 1
            id = "#{base}-#{n}"
          end
          used << id
          %(<h#{level} id="#{id}"#{attrs}>#{inner}</h#{level}>)
        end
      end

      private def own_id(attrs : String?, inner : String) : String?
        if m = attrs.try(&.match(Page::ID))
          m[1]? || m[2]?
        else
          inner.match(EXPLICIT_ID).try(&.[1])
        end
      end
    end

    # Transparent: the output format is whatever the filename says next.
    class Jinja < Chain::Processor
      def ext : String
        "j2"
      end

      def call(input : Bytes, ctx : Chain::Context) : Bytes
        call_text(input, ctx) do |source|
          bindings = {} of String => Crinja::Value
          bindings["site"] = Crinja::Value.new(ctx.site)
          if page = ctx.page
            bindings["page"] = Crinja::Value.new(page)
          end
          ctx.vars.each { |k, v| bindings[k] = v }
          template(source, ctx).render(bindings)
        end
      rescue e : Crinja::Error | Crinja::TemplateNotFoundError
        raise Error.new("in #{ctx.origin}: #{e.message}", cause: e)
      end

      private def template(source : String, ctx : Chain::Context) : Crinja::Template
        return ctx.env.from_string(source) unless ctx.reused?
        ctx.env.cache.fetch(ctx.env, "", ctx.origin, source) { ctx.env.from_string(source) }
      end
    end

    # Sass/SCSS via libsass. `style.css.scss` and `style.scss` both produce
    # `style.css`; `.sass` is the indented syntax. `@import` looks next to
    # the source file first, then in every static directory (site, then
    # themes), so a site can override a theme's partial.
    class Sass < Chain::Processor
      def initialize(@ext : String = "scss", @style : ::Sass::OutputStyle = ::Sass::OutputStyle::NESTED)
      end

      def ext : String
        @ext
      end

      def produces : String?
        "css"
      end

      def self.style(name : String) : ::Sass::OutputStyle
        ::Sass::OutputStyle.parse(name)
      rescue ArgumentError
        raise Error.new("config: unknown sass style #{name.inspect} (nested, expanded, compact, compressed)")
      end

      def call(input : Bytes, ctx : Chain::Context) : Bytes
        call_text(input, ctx) do |source|
          ::Sass.compile(source, include_path: include_paths(ctx).join(':'), output_style: @style,
            is_indented_syntax_src: @ext == "sass", input_path: ctx.origin)
        end
      rescue e : ::Sass::CompilerError
        raise Error.new("in #{ctx.origin}: #{e.message}", cause: e)
      end

      # The importing file's directory, then the same relative directory in
      # every static directory (site first, then themes), then the static
      # roots. So `css/main.scss` importing "vars" finds the site's
      # `css/_vars.scss` before a theme's.
      private def include_paths(ctx : Chain::Context) : Array(String)
        statics = ctx.site.config.static_dirs
        origin_dir = File.dirname(ctx.origin)
        paths = [origin_dir]
        if base = statics.find { |d| ctx.origin.starts_with?(d + "/") }
          rel = File.dirname(ctx.origin[(base.size + 1)..])
          statics.each { |d| paths << File.join(d, rel) } unless rel == "."
        end
        paths.concat(statics)
        paths.uniq.select { |d| Dir.exists?(d) }
      end
    end

    # A deliberately simple html -> txt converter. It exists to make the
    # converter mechanism real and testable; a pdf converter would be
    # registered the same way.
    class HtmlToText < Chain::Converter
      def from : String
        "html"
      end

      def to : String
        "txt"
      end

      def call(input : Bytes, ctx : Chain::Context) : Bytes
        call_text(input, ctx) do |html|
          text = html.gsub(/<(script|style)\b[^>]*>.*?<\/\1\s*>/im, "")
          text = text.gsub(/<\s*br\b[^>]*>\n?|<\s*\/(p|h[1-6]|li|div|tr)\s*>/i, "\n")
          text = text.gsub(/<[^>]*>/, "")
          HTML.unescape(text).gsub(/[ \t]+\n/, "\n").gsub(/\n{3,}/, "\n\n").strip + "\n"
        end
      end
    end

    def self.default_registry(config : Config) : Chain::Registry
      default_registry(config.markdown, Markdown.formatter(config.highlight_theme, config.line_numbers?),
        Sass.style(config.sass_style), Markdown.formatter(config.highlight_dark_theme, config.line_numbers?))
    end

    def self.default_registry(markdown = Markd::Options.new, formatter : Tartrazine::Html? = nil,
                              sass_style = ::Sass::OutputStyle::NESTED, dark_formatter : Tartrazine::Html? = nil) : Chain::Registry
      Chain::Registry.new
        .register(Markdown.new(markdown, formatter, dark_formatter))
        .register(Sass.new("scss", sass_style))
        .register(Sass.new("sass", sass_style))
        .register(Jinja.new)
        .register(HtmlToText.new)
    end
  end
end
