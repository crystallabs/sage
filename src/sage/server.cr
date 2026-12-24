require "http/server"

module Sage
  # Development server: serves the output directory (index.html for
  # directories), rebuilds when a source file changes, and reloads open
  # browser tabs after each rebuild via a small injected script. A site whose
  # `base_url` has a path is served below that path, as it will be once
  # deployed, so that a link which lacks it fails here too.
  class Server
    @generation = 0
    @base_path = "/"

    def initialize(@root : String, @port : Int32 = 1313, @drafts : Bool = false, @base_url : String? = nil)
    end

    def run
      config = Config.load(@root)
      outdir = config.output_dir
      before = fingerprint(config) # so that an edit during the build counts
      rebuild

      handler = Handler.new(outdir, -> { @generation }, -> { @base_path })
      server = HTTP::Server.new([Logger.new, handler])
      address = server.bind_tcp("127.0.0.1", @port)
      STDERR.puts "serving #{outdir} at http://#{address}#{@base_path}"
      spawn watch(config, before)
      server.listen
    end

    private def rebuild
      base_url = @base_url || "http://127.0.0.1:#{@port}#{Config.load(@root).base_path}"
      @base_path = Builder.build(@root, drafts: @drafts, base_url: base_url).config.base_path
      @generation += 1
    rescue e
      # Whatever it was, keep serving and watching: the next edit may fix it.
      STDERR.puts "build failed: #{e.message}"
    end

    private def watch(config : Config, last : UInt64)
      loop do
        sleep 1.second
        now = fingerprint(config)
        next if now == last
        STDERR.puts "change detected, rebuilding"
        # The configuration says which directories to watch.
        config = reload(config)
        last = fingerprint(config)
        rebuild
      end
    end

    private def reload(config : Config) : Config
      Config.load(@root)
    rescue
      config # rebuilding reports the error
    end

    private def fingerprint(config : Config) : UInt64
      h = 0_u64
      dirs = [config.content_dir] + config.layout_dirs + config.static_dirs + config.data_dirs
      files = [File.join(@root, "config.yml")]
      dirs.each { |d| Files.list(d).each { |rel| files << File.join(d, rel) } }
      files.each do |f|
        info = File.info?(f) || next
        h = h &* 31 &+ f.hash &+ info.modification_time.to_unix_ns.to_u64! &+ info.size
      end
      h
    rescue File::Error
      0_u64 # unreadable for now; differs again once it can be read
    end

    # Every open tab asks for the generation once a second; logging that
    # would bury the build's own messages.
    class Logger < HTTP::LogHandler
      def call(context)
        context.request.path == Handler::RELOAD_PATH ? call_next(context) : super
      end
    end

    class Handler
      include HTTP::Handler

      RELOAD_PATH = "/__sage/generation"

      def initialize(@dir : String, @generation : -> Int32, @base_path : -> String = -> { "/" })
      end

      def call(context)
        req = context.request.path
        if req == RELOAD_PATH
          context.response.content_type = "text/plain"
          context.response.print @generation.call
          return
        end

        rel = URI.decode(req).lstrip('/')
        if rel.includes?('\0')
          context.response.respond_with_status(:bad_request)
          return
        end
        base = @base_path.call
        return context.response.redirect(base) if rel.empty? && base != "/"
        unless rel = below(base, rel)
          context.response.respond_with_status(:not_found)
          return
        end
        serve(context, req, File.expand_path(rel, @dir))
      end

      # What is left of *rel* below the path of the site, nil when it is
      # not there. That path without its slash is the site's directory too.
      private def below(base : String, rel : String) : String?
        base = URI.decode(base).lchop('/')
        "#{rel}/" == base ? "" : rel.lchop?(base)
      end

      private def serve(context : HTTP::Server::Context, req : String, path : String)
        unless path == @dir || path.starts_with?(@dir + "/")
          context.response.respond_with_status(:forbidden)
          return
        end
        if File.directory?(path)
          unless req.ends_with?('/')
            query = context.request.query.try { |q| "?#{q}" }
            context.response.redirect("/#{req.lstrip('/')}/#{query}")
            return
          end
          path = File.join(path, "index.html")
        end
        unless File.file?(path)
          context.response.respond_with_status(:not_found)
          return
        end
        context.response.content_type = MIME.from_filename(path, "application/octet-stream")
        if path.ends_with?(".html")
          context.response.print inject(File.read(path))
        else
          File.open(path) { |f| IO.copy(f, context.response) }
        end
      end

      private def inject(html : String) : String
        script = <<-HTML
          <script>
          (function () {
            var g0 = "#{@generation.call}";
            setInterval(function () {
              fetch("#{RELOAD_PATH}", {cache: "no-store"}).then(function (r) { return r.text(); })
                .then(function (g) { if (g !== g0) location.reload(); }).catch(function () {});
            }, 1000);
          })();
          </script>
          HTML
        if i = html.rindex("</body>")
          html[0...i] + script + html[i..]
        else
          html + script
        end
      end
    end
  end
end
