require "html"

module Sage
  # Moves output below the path of `base_url`, for a site that is not at the
  # root of its host, as in `https://me.github.io/repo/`.
  #
  # Content, configuration and templates are all written as if the site were
  # at the root: `/about/` is its page there, whatever `base_url` says. This
  # adds the path to such urls in finished files, and nowhere else, so that
  # no link depends on its author having thought of it. It covers attributes
  # and styles in html, `url()` and `@import` in css, and tags in xml, also
  # those of html that a feed carries escaped or as CDATA. Scripts and json
  # are left alone, since what is a url in them cannot be told; they can use
  # `site.base_path`.
  class Subpath
    # After a tag's name. As in browsers, a quote counts only after `=`.
    ATTRS = %q((?:[^>=]++|=\s*+"[^"]*+"|=\s*+'[^']*+'|=)*+)
    TAG   = "<[a-z]#{ATTRS}>"
    # Elements whose content is not markup.
    RAW  = "(<(script|style|textarea|title)(?=[\\s/>])#{ATTRS}>)(.*?)(?=</\\2)"
    HTML = /<!--.*?-->|#{RAW}|(#{TAG})/im
    XML  = /<!--.*?-->|<!\[CDATA\[(.*?)\]\]>|(&lt;[a-z](?:[^&<]++|&(?!gt;))*+&gt;)|(#{TAG}|<\?xml-stylesheet\s.*?\?>)/im
    CSS  = /(\burl\(\s*(?:["']|&quot;|&#3[49];)?\s*|@import\s+["'])(\/(?!\/)[^\s"')]*)/i
    ATTR = /([^\s"'>\/=]+)(\s*=\s*)("[^"]*"|'[^']*'|[^\s"'>]+)/
    # A candidate in `srcset`: its url, which may contain commas but not end
    # in one, and its descriptors.
    CANDIDATE = /([\s,]*)(\S*[^\s,])(,|[^,]*)/

    # *base* is the path, with a slash at both ends. *outputs* are the paths
    # of all files of the site, relative to its root.
    def initialize(@base : String, @outputs : Set(String))
    end

    def call(rel : String, content : Bytes) : Bytes
      case File.extname(rel).downcase
      when ".html", ".htm", ".xhtml", ".svg" then edit(content) { |s| html(s) }
      when ".xml", ".rss", ".atom"           then edit(content) { |s| xml(s) }
      when ".css"                            then edit(content) { |s| css(s) }
      else                                        content
      end
    end

    # A static file may be in any encoding. Latin-1 gives every byte a
    # character, so other files come out as they were but for the urls.
    private def edit(content : Bytes, & : String -> String) : Bytes
      text = String.new(content)
      return (yield text).to_slice if text.valid_encoding?
      (yield String.new(content, "ISO-8859-1")).encode("ISO-8859-1")
    end

    private def html(text : String) : String
      text.gsub(HTML) do |token|
        if open = $1?
          name, body = $2, $3
          tag(open) + (name.downcase == "style" ? css(body) : body)
        else
          $4? ? tag(token) : token
        end
      end
    end

    private def xml(text : String) : String
      text.gsub(XML) do |token|
        if cdata = $1?
          "<![CDATA[#{html(cdata)}]]>"
        elsif $2?
          plain = ::HTML.unescape(token)
          moved = tag(plain)
          moved == plain ? token : ::HTML.escape(moved)
        else
          $3? ? tag(token) : token
        end
      end
    end

    private def css(text : String) : String
      text.gsub(CSS) { "#{$1}#{url($2)}" }
    end

    private def tag(text : String) : String
      name = text[/\A<([^\s\/>]+)/, 1].downcase
      text.gsub(ATTR) do
        key, equals, value = $1, $2, $3
        quote = value[0].in?('"', '\'') ? value[0].to_s : ""
        value = value[1..-2] unless quote.empty?
        "#{key}#{equals}#{quote}#{attribute(name, key.downcase, value, text)}#{quote}"
      end
    end

    private def attribute(tag : String, key : String, value : String, text : String) : String
      case key
      when "href", "src", "xlink:href", "action", "formaction", "poster", "cite", "background"
        url(value)
      when "srcset", "imagesrcset"
        value.gsub(CANDIDATE) { "#{$1}#{url($2)}#{$3}" }
      when "style"
        css(value)
      when "data"
        tag == "object" ? url(value) : value
      when "content"
        # `0; url=/new/`, as in the page of an alias.
        return value unless tag == "meta" && text.matches?(/\shttp-equiv\s*=\s*["']?refresh\b/i)
        value.sub(/(\burl\s*=\s*["']?)(.*)/i) { "#{$1}#{url($2)}" }
      else
        value
      end
    end

    # Leaves alone what is not a path from the root, and a path that has the
    # base already. It is not enough for that to start with it: in a site at
    # `/blog/`, `/blog/post/` is most likely a page of its section `blog`.
    private def url(url : String) : String
      path = url.lstrip
      return url if !path.starts_with?('/') || path.starts_with?("//")
      inner = path == @base.rchop('/') ? "" : path.lchop?(@base)
      return url if inner && !output?(path.lchop('/')) && output?(inner)
      "#{@base}#{path.lchop('/')}"
    end

    private def output?(path : String) : Bool
      path = URI.decode(path.partition(/[?#]/)[0]).rstrip('/')
      @outputs.includes?(path) || @outputs.includes?(path.empty? ? "index.html" : "#{path}/index.html")
    end
  end
end
