require "crinja"
require "html"

module Sage
  # A file that belongs to a page directory and is emitted next to the page.
  class Resource
    include Crinja::Object

    getter source_path : String
    # Path relative to the page directory, using output (not source) names.
    getter rel_path : String
    getter resolved : Chain::Resolved
    getter page : Page

    def initialize(@source_path, @rel_path, @resolved, @page)
    end

    def format : String?
      @resolved.format
    end

    def url : String
      @page.dir_url + @rel_path
    end

    def permalink : String
      @page.site.absolute_url(url)
    end

    def name : String
      File.basename(@rel_path)
    end

    def crinja_attribute(attr : Crinja::Value) : Crinja::Value
      value = case attr.to_string
              when "url"       then url
              when "permalink" then permalink
              when "name"      then name
              when "path"      then rel_path
              when "format"    then format
              else                  Crinja::Undefined.new(attr.to_s)
              end
      Crinja::Value.new(value)
    end
  end

  # One source file of a page: index.md, index.xml.j2, ...
  class Variant
    getter source_path : String
    getter resolved : Chain::Resolved
    getter data : FrontMatter::Data
    getter body : String

    def initialize(@source_path, @resolved, @data, @body)
    end

    def format : String
      @resolved.format || raise Error.new("#{@source_path}: no output format")
    end
  end

  # A per-page scratch space: content (shortcodes) writes to it while it
  # renders, layouts read it afterwards.
  class Store
    include Crinja::Object

    getter data = {} of String => Crinja::Value

    def get(key : String) : Crinja::Value
      @data[key]? || Crinja::Value.new(Crinja::Undefined.new(key))
    end

    # A list is copied, since `append` adds to it in place and it may well
    # come from somewhere else, such as `page.params`.
    def set(key : String, value : Crinja::Value)
      list = value.raw.as?(Array(Crinja::Value))
      @data[key] = list ? Crinja::Value.new(list.dup) : value
    end

    def append(key : String, value : Crinja::Value)
      list = @data[key]?.try(&.raw).as?(Array(Crinja::Value))
      unless list
        list = [] of Crinja::Value
        @data[key] = Crinja::Value.new(list)
      end
      list << value
    end

    def crinja_attribute(attr : Crinja::Value) : Crinja::Value
      get(attr.to_string)
    end

    def crinja_call(name : String) : Crinja::Callable | Crinja::Callable::Proc?
      case name
      when "get"
        ->(a : Crinja::Arguments) { get(Values.argument(a, 0, "store.get").to_s) }
      when "set"
        ->(a : Crinja::Arguments) { set(Values.argument(a, 0, "store.set").to_s, Values.argument(a, 1, "store.set")); Crinja::Value.new("") }
      when "append"
        ->(a : Crinja::Arguments) { append(Values.argument(a, 0, "store.append").to_s, Values.argument(a, 1, "store.append")); Crinja::Value.new("") }
      end
    end
  end

  # A heading of the rendered content. `number` is its section number
  # ("2.1.3"), counted from the page's top heading level, with a 0 for a
  # level the page skipped (h2 straight to h4 gives "1.0.1").
  record Heading, level : Int32, id : String, text : String, number : String = "" do
    include Crinja::Object

    def crinja_attribute(attr : Crinja::Value) : Crinja::Value
      value = case attr.to_string
              when "level"  then level
              when "id"     then id
              when "text"   then text
              when "number" then number
              else               Crinja::Undefined.new(attr.to_s)
              end
      Crinja::Value.new(value)
    end
  end

  record Link, url : String, text : String do
    include Crinja::Object

    def external? : Bool
      url.matches?(/\A([a-z][a-z0-9+.-]*:)?\/\//i)
    end

    def crinja_attribute(attr : Crinja::Value) : Crinja::Value
      value = case attr.to_string
              when "url"      then url
              when "text"     then text
              when "external" then external?
              else                 Crinja::Undefined.new(attr.to_s)
              end
      Crinja::Value.new(value)
    end
  end

  class Page
    include Crinja::Object

    # A page either lists other pages or it doesn't. The home page, sections,
    # taxonomies and terms are all lists; what they list differs.
    enum Kind
      Page
      List

      def to_s : String
        super.downcase
      end
    end

    getter site : Site
    # Directory relative to the content root: "" for home, "blog/hello" ...
    getter dir : String
    property kind : Kind
    getter variants = [] of Variant
    getter resources = [] of Resource
    getter children = [] of Page
    property parent : Page?
    getter data : FrontMatter::Data
    getter store = Store.new
    # The regular pages before and after this one in their parent's order;
    # nil at either end, and for lists.
    property next : Page?
    property prev : Page?

    # Rendered body per format, filled by the renderer.
    @content = {} of String => Bytes
    # What has been extracted from the html content, until it changes.
    @html : String?
    @headings : Array(Heading)?
    @links : Array(Link)?
    @summary : String?
    @plain : String?

    # Derived from the graph and the front matter, once that is loaded.
    @output_dir : String?
    @date : Time?
    @date_known = false
    @params : Crinja::Value?
    # Set on taxonomy pages (/tags/) and term pages (/tags/foo/).
    property taxonomy : String?
    property term : String?
    getter term_pages = [] of Page

    def initialize(@site, @dir, @kind, @data = FrontMatter::Data.new, @variants = [] of Variant,
                   @taxonomy = nil, @term = nil)
    end

    def synthetic? : Bool
      @variants.empty?
    end

    def home? : Bool
      @dir.empty?
    end

    def title : String
      if t = Values.text?(@data["title"]?)
        t
      elsif term = @term
        term
      elsif tax = @taxonomy
        tax.capitalize
      elsif home?
        @site.config.title
      else
        File.basename(@dir).tr("-_", "  ").capitalize
      end
    end

    def date : Time?
      return @date if @date_known
      @date = Values.time?(@data["date"]?)
      @date_known = @site.loaded?
      @date
    end

    # Sorts newest first; a page without a date counts as very old.
    def age : Time::Span
      Time::UNIX_EPOCH - (date || Time::UNIX_EPOCH)
    end

    def draft? : Bool
      Values.flag?(@data["draft"]?)
    end

    def weight : Int64?
      @data["weight"]?.try(&.as_i64?)
    end

    def layout : String?
      Values.text?(@data["layout"]?)
    end

    def slug : String
      Values.text?(@data["slug"]?) || File.basename(@dir)
    end

    # Items per page for list pages; 0 disables pagination.
    def paginate : Int32
      @data["paginate"]?.try(&.as_i?) || @site.config.paginate
    end

    # Top-level section name, "" for the home page.
    def section : String
      @dir.split('/').first? || ""
    end

    # Output directory relative to the output root; also the URL path.
    # In order: `url` from front matter; a `permalinks` pattern for the
    # section (regular pages only); else the parent's output directory plus
    # this page's slug, so a section's slug applies to everything below it.
    def output_dir : String
      return find_output_dir unless @site.loaded?
      @output_dir ||= find_output_dir
    end

    private def find_output_dir : String
      return "" if home?
      if u = url_path
        return u unless file_url?
        d = File.dirname(u)
        return d == "." ? "" : d
      end
      if @kind.page? && (pattern = @site.config.permalinks[section]?)
        return Page.tidy(expand_permalink(pattern))
      end
      Page.tidy("#{parent.try(&.output_dir)}/#{slug}")
    end

    # `url` from front matter as a path relative to the output root.
    private def url_path : String?
      @data["url"]?.try(&.as_s?).try { |u| Page.tidy(u) }
    end

    # Drops empty and `.` components, so that a path is spelled the way a
    # listing of the output directory spells it.
    def self.tidy(path : String) : String
      path.split('/').reject! { |c| c.empty? || c == "." }.join('/')
    end

    PERMALINK_TOKEN = /:(year|month|day|slug|section|title|filename)/

    private def expand_permalink(pattern : String) : String
      pattern.gsub(PERMALINK_TOKEN) do
        case $1
        when "year"     then dated.to_s("%Y")
        when "month"    then dated.to_s("%m")
        when "day"      then dated.to_s("%d")
        when "slug"     then slug
        when "section"  then section
        when "title"    then Site.slugify(title)
        when "filename" then File.basename(@dir)
        else                 $0
        end
      end
    end

    private def dated : Time
      date || raise Error.new("#{@dir}: permalink pattern uses a date but the page has none")
    end

    # Old urls that should redirect here, from `aliases:` in front matter.
    def aliases : Array(String)
      case v = @data["aliases"]?.try(&.raw)
      when Array  then v.map(&.raw.to_s)
      when String then [v]
      else             [] of String
      end
    end

    # Formats this page is rendered in, from `outputs:` in front matter.
    # Nil means every format that has a variant or a matching layout; an
    # empty list produces no output at all while the page stays in the
    # site graph. The key never adds a format, it only restricts.
    def outputs : Array(String)?
      case v = @data["outputs"]?.try(&.raw)
      when Array  then v.map(&.raw.to_s)
      when String then [v]
      when Bool   then v ? nil : [] of String
      end
    end

    # `url: /404.html` names a file instead of a directory: the page's
    # output of that format goes exactly there, and no other formats are
    # produced for it. A version, as in `/docs/v1.0`, is not an extension.
    def file_url? : Bool
      !!@data["url"]?.try(&.as_s?).try(&.matches?(FILE_EXTENSION))
    end

    FILE_EXTENSION = /\.[A-Za-z][A-Za-z0-9]*\z/

    def url : String
      file_url? ? "/#{url_path}" : dir_url
    end

    # Url of the output directory. Resources and the further pages of a
    # paginated list live there; it differs from `url` for a file url.
    def dir_url : String
      out = output_dir
      out.empty? ? "/" : "/#{out}/"
    end

    # Where the output for *format* goes, relative to the output root.
    def output_path(format : String) : String
      if file_url? && File.extname(url).lchop('.') == format
        url.lchop('/')
      else
        File.join(output_dir, "index.#{format}")
      end
    end

    def permalink : String
      @site.absolute_url(url)
    end

    # What this page lists: tagged pages for a term, child pages otherwise.
    def pages : Array(Page)
      @term ? @term_pages : @children
    end

    def regular_pages : Array(Page)
      pages.select(&.kind.page?)
    end

    def siblings : Array(Page)
      (parent.try(&.children) || [] of Page).select(&.kind.page?)
    end

    # Values of a taxonomy given in front matter, e.g. tags.
    def term_values(taxonomy : String) : Array(String)
      case v = @data[taxonomy]?.try(&.raw)
      when Array  then v.map(&.raw.to_s)
      when String then [v]
      when Nil    then [] of String
      else             [v.to_s]
      end
    end

    # Term pages this page is filed under, for one taxonomy.
    def terms_for(taxonomy : String) : Array(Page)
      @site.term_pages(taxonomy, term_values(taxonomy))
    end

    def content?(format : String) : Bytes?
      @content[format]?
    end

    def set_content(format : String, body : Bytes)
      @content[format] = body
      forget_extracts
    end

    def clear_content
      @content.clear
      forget_extracts
    end

    private def forget_extracts
      @html = @headings = @links = @summary = @plain = nil
    end

    def html : String
      @html ||= begin
        text = String.new(@content["html"]? || Bytes.empty)
        raise Error.new("#{@dir}: html content is not valid UTF-8") unless text.valid_encoding?
        text
      end
    end

    # The attributes are matched separately, so that `data-id` is not taken
    # for `id`.
    HEADING = /<h([1-6])(\s[^>]*)?>(.*?)<\/h\1>/m
    ID      = /\sid=(?:"([^"]*)"|'([^']*)')/
    LINK    = /<a(\s[^>]*)>(.*?)<\/a>/m
    HREF    = /\shref=(?:"([^"]*)"|'([^']*)')/
    PARA    = /<p(?:\s[^>]*)?>(.*?)<\/p>/m

    # Headings of the html content, in document order, for building a TOC.
    def headings : Array(Heading)
      @headings ||= find_headings
    end

    private def find_headings : Array(Heading)
      found = html.scan(HEADING).map do |m|
        text = strip_tags(m[3])
        id = m[2]?.try(&.match(ID)).try { |a| a[1]? || a[2]? }
        {m[1].to_i, id || Site.slugify(text), text}
      end
      top = found.min_of?(&.[0]) || 1
      counters = Array(Int32).new(6, 0)
      found.map do |(level, id, text)|
        counters[level - 1] += 1
        counters.fill(0, level..)
        Heading.new(level, id, text, counters[(top - 1)...level].join('.'))
      end
    end

    # Links in the html content, unique by url, in order of first appearance.
    def links : Array(Link)
      @links ||= find_links
    end

    private def find_links : Array(Link)
      seen = Set(String).new
      html.scan(LINK).compact_map do |m|
        href = m[1].match(HREF) || next
        url = HTML.unescape(href[1]? || href[2])
        next if seen.includes?(url)
        seen << url
        Link.new(url, strip_tags(m[2]))
      end
    end

    # Front matter `summary`, else `description`, else the first paragraph.
    def summary : String
      @summary ||= @data["summary"]?.try(&.as_s?) ||
                   @data["description"]?.try(&.as_s?) ||
                   html.match(PARA).try { |m| strip_tags(m[1]) } ||
                   ""
    end

    # Text content of the html, for search indexes and the like.
    def plain : String
      @plain ||= begin
        text = html.gsub(/<(script|style)[^>]*>.*?<\/\1>/m, "")
        text = text.gsub(/<br\b[^>]*>\n?|<\/(p|h[1-6]|li|div|tr|pre)>/i, "\n")
        strip_tags(text).gsub(/[ \t]+\n/, "\n").gsub(/\n{3,}/, "\n\n")
      end
    end

    private def strip_tags(html : String) : String
      HTML.unescape(html.gsub(/<[^>]*>/, "")).strip
    end

    def resource(rel : String) : Resource?
      @resources.find { |r| r.rel_path == rel }
    end

    # Weight ascending (unweighted last), then date descending, then title.
    def sort_children!
      @children.sort_by! { |p| {p.weight || Int64::MAX, p.age, p.title} }
    end

    def to_s(io)
      io << "#<Page " << url << " " << kind << ">"
    end

    def crinja_attribute(attr : Crinja::Value) : Crinja::Value # ameba:disable Metrics/CyclomaticComplexity
      name = attr.to_string
      value = case name
              when "title"         then title
              when "date"          then date
              when "url"           then url
              when "permalink"     then permalink
              when "path"          then @dir
              when "kind"          then @kind.to_s
              when "section"       then section
              when "slug"          then slug
              when "draft"         then draft?
              when "weight"        then weight
              when "content"       then Crinja::SafeString.new(html)
              when "summary"       then summary
              when "plain"         then plain
              when "layout"        then layout
              when "params"        then @params ||= Values.dict(@data)
              when "parent"        then parent
              when "children"      then @children
              when "pages"         then pages
              when "regular_pages" then regular_pages
              when "next"          then self.next
              when "prev"          then prev
              when "resources"     then @resources
              when "taxonomy"      then @taxonomy
              when "term"          then @term
              when "synthetic"     then synthetic?
              when "home"          then home?
              when "store"         then @store
              when "headings"      then headings
              when "links"         then links
              when "aliases"       then aliases
              when "outputs"       then outputs
              else
                # Fall through to front matter, so `page.author` works.
                if v = @data[name]?
                  return Values.from_yaml(v)
                end
                Crinja::Undefined.new(name)
              end
      Crinja::Value.new(value)
    end

    def crinja_call(name : String) : Crinja::Callable | Crinja::Callable::Proc?
      case name
      when "terms_for"
        ->(args : Crinja::Arguments) { Crinja::Value.new(terms_for(Values.argument(args, 0, "page.terms_for").to_s)) }
      when "resource"
        ->(args : Crinja::Arguments) { Crinja::Value.new(resource(Values.argument(args, 0, "page.resource").to_s)) }
      end
    end
  end

  # One page of a paginated list. Every list layout receives one, even when
  # the list is not paginated (then it holds all pages and total is 1).
  class Paginator
    include Crinja::Object

    getter page : Page
    getter pages : Array(Page)
    getter number : Int32
    getter total : Int32

    def initialize(@page, @pages, @number, @total)
    end

    def url(n : Int32 = @number) : String
      n == 1 ? @page.url : "#{@page.dir_url}page/#{n}/"
    end

    def output_path : String
      n = @number
      n == 1 ? @page.output_path("html") : File.join(@page.output_dir, "page", n.to_s, "index.html")
    end

    def crinja_attribute(attr : Crinja::Value) : Crinja::Value
      value = case attr.to_string
              when "pages"    then @pages
              when "number"   then @number
              when "total"    then @total
              when "url"      then url
              when "first"    then @number == 1
              when "last"     then @number == @total
              when "prev_url" then @number > 1 ? url(@number - 1) : nil
              when "next_url" then @number < @total ? url(@number + 1) : nil
              when "urls"     then (1..@total).map { |n| url(n) }
              else                 Crinja::Undefined.new(attr.to_s)
              end
      Crinja::Value.new(value)
    end
  end
end
