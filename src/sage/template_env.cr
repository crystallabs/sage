require "crinja"
require "markd"

module Sage
  # Builds the Crinja environment shared by every template render in a build.
  #
  # Extra filters:   date(format), markdown, absurl, slugify, json, and a
  #                  sort that puts missing values last in either direction
  # Extra functions: ref(path) -> url of the page at that content path,
  #                  highlight_css(theme="") -> stylesheet for the configured
  #                    highlighting themes, or for the named theme alone,
  #                  error(message) -> fails the build; for shortcodes
  #
  # Shortcodes are ordinary Jinja macros in layouts/shortcodes.j2. They are
  # imported once into the environment's root context, so every template
  # and content file can call them without importing.
  module TemplateEnv
    # The files don't change during a build, so a template that many pages
    # extend or include is looked up, read and parsed only once.
    class Loader < Crinja::Loader::FileSystemLoader
      @templates = {} of String => Crinja::Template

      def load(env, name)
        @templates[name] ||= super
      end
    end

    def self.build(site : Site) : Crinja
      crinja = Crinja.new
      layout_dirs = site.config.layout_dirs.select { |d| Dir.exists?(d) }
      crinja.loader = Loader.new(layout_dirs) unless layout_dirs.empty?

      crinja.filters["date"] = Crinja.filter({format: "%Y-%m-%d"}) do
        raw = target.raw
        t = raw.is_a?(String) ? Values.parse_time(raw) : raw.as?(Time)
        if t
          t.to_s(arguments["format"].to_s)
        else
          ""
        end
      end

      crinja.filters["sort"] = Crinja.filter({reverse: false, case_sensitive: false, attribute: nil}) do
        sort(target.to_a, arguments["attribute"].raw.as?(String), arguments["reverse"].truthy?, arguments["case_sensitive"].truthy?)
      end

      crinja.filters["markdown"] = Crinja.filter do
        Crinja::SafeString.new(Markd.to_html(target.to_s, site.config.markdown))
      end

      crinja.filters["absurl"] = Crinja.filter do
        url = target.to_s
        url =~ /\A([A-Za-z][A-Za-z0-9+.-]*:|\/\/)/ ? url : site.absolute_url(url)
      end

      crinja.filters["slugify"] = Crinja.filter do
        Site.slugify(target.to_s)
      end

      # Crinja's tojson html-escapes its output; this one is plain JSON,
      # marked safe. Use `| json | forceescape` inside html attributes.
      crinja.filters["json"] = Crinja.filter do
        Crinja::SafeString.new(JSON.build { |b| Values.json(target, b) })
      end

      crinja.functions["ref"] = Crinja.function({path: ""}) do
        path = arguments["path"].to_s
        page = site.find(path) || raise Crinja::RuntimeError.new("ref: no page at #{path.inspect}")
        page.url
      end

      # Lets a shortcode reject bad input, such as a key that names nothing.
      # (The conditional keeps the block from being typed NoReturn.)
      crinja.functions["error"] = Crinja.function({message: ""}) do
        message = arguments["message"].to_s
        message.empty? ? "" : raise Crinja::RuntimeError.new(message)
      end

      crinja.functions["highlight_css"] = Crinja.function({theme: ""}) do
        theme = arguments["theme"].to_s
        css = if theme.empty?
                site.registry.processors["md"]?.as?(Processors::Markdown).try(&.css) || ""
              else
                begin
                  Processors::Markdown.css(theme)
                rescue Error
                  raise Crinja::RuntimeError.new("highlight_css: unknown theme #{theme.inspect}")
                end
              end
        Crinja::SafeString.new(css)
      end

      # Last, so that the files can use everything defined above.
      import_shortcodes(crinja, layout_dirs)
      crinja
    end

    # Like Crinja's own `sort`, except that values without the attribute come
    # last in reverse order too, and that it is looked up only once for each.
    private def self.sort(values : Array(Crinja::Value), attribute : String?, reverse : Bool, exact : Bool) : Array(Crinja::Value)
      keyed = values.map { |v| {attribute ? v[attribute] : v, v} }
      missing, present = keyed.partition { |k| k[0].raw.nil? || k[0].undefined? }
      present.sort! do |x, y|
        a, b = x[0], y[0]
        !exact && a.string? && b.string? ? a.as_s.compare(b.as_s, true) : a <=> b
      end
      present.reverse! if reverse
      (present + missing).map(&.[1])
    end

    # Macros from every shortcodes.j2 go into the root context. Theme files
    # are loaded first so that the site's definitions win.
    private def self.import_shortcodes(crinja : Crinja, layout_dirs : Array(String))
      layout_dirs.reverse_each do |dir|
        path = File.join(dir, "shortcodes.j2")
        next unless File.exists?(path)
        begin
          # Rendering in the root context defines the macros there.
          crinja.from_string(File.read(path)).render(IO::Memory.new, crinja)
        rescue e : Crinja::Error | Crinja::TemplateNotFoundError
          raise Error.new("in #{path}: #{e.message}", cause: e)
        end
      end
    end
  end
end
