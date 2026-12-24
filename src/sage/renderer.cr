require "file_utils"
require "html"

module Sage
  # Renders pages and resources into the output directory.
  #
  # Layout lookup for a page of kind K (page or list), format F and top-level
  # section S tries, in order, the names: `layout` from front matter if set,
  # `home` for the home page, then K; each first under `layouts/S/` and then
  # under `layouts/`. A layout matches when its resolved base name equals
  # the candidate and its resolved format equals F. So `layouts/page.html.j2`
  # serves html, `layouts/list.xml.j2` serves xml, and `layouts/tags/list.html.j2`
  # serves both /tags/ and /tags/foo/.
  class Renderer
    getter site : Site
    getter env : Crinja
    getter output_dir : String

    # {subdir, base, format} => absolute path of the layout file
    @layouts = {} of {String, String, String} => String
    @layout_formats = Set(String).new
    @layout_sources = {} of String => Bytes
    # Output directories known to exist.
    @made = Set(String).new
    @registry : Chain::Registry
    getter changed = 0
    getter unchanged = 0

    # With *touch*, files whose content is unchanged still get a fresh
    # mtime, so that after a build every current output file is newer than
    # the build's start and stale files can be found by age.
    def initialize(@site, @env, @output_dir = site.config.output_dir, @touch = false)
      @registry = site.registry
      index_layouts
    end

    # One output file: where it goes, where it came from, and how to make
    # its bytes. Producing is deferred so that a plan can be computed
    # without rendering anything.
    record Job, rel : String, origin : String, produce : -> Bytes

    # Every output file this site produces, computed from the site graph
    # alone. Collisions between outputs are detected here.
    def plan : Array(Job)
      jobs = [] of Job
      @site.pages.each { |p| plan_page(p, jobs) }
      @site.pages.each { |p| plan_aliases(p, jobs) }
      @site.pages.each { |p| p.resources.each { |r| plan_resource(r, jobs) } }
      plan_static(jobs)
      seen = {} of String => String
      jobs.each do |j|
        if j.rel.includes?("..") && j.rel.split('/').includes?("..")
          raise Error.new("#{j.origin}: output path #{j.rel} must not contain `..`")
        end
        if prev = seen[j.rel]?
          raise Error.new("output collision at #{j.rel}: #{prev} and #{j.origin}")
        end
        seen[j.rel] = j.origin
      end
      jobs
    end

    # With *clean* the output directory is removed first, though not before
    # the plan has turned out to be free of collisions.
    def build(clean : Bool = false) : Int32
      @changed = @unchanged = 0
      jobs = plan
      FileUtils.rm_rf(@output_dir) if clean && Dir.exists?(@output_dir)
      @made.clear
      make_dir(@output_dir)
      # Process every page body before rendering any layout, so that a
      # layout can use the content of other pages (a feed for a section).
      @site.pages.each { |p| process_variants(p) }
      base = @site.config.base_path
      subpath = Subpath.new(base, jobs.map(&.rel).to_set) unless base == "/"
      jobs.each do |j|
        content = j.produce.call
        write(j.rel, subpath ? subpath.call(j.rel, content) : content)
      end
      jobs.size
    end

    # Files under the output directory that the plan does not produce.
    # Absolute paths, sorted. Needs no build.
    def orphans : Array(String)
      diff.extra.map { |rel| File.join(@output_dir, rel) }
    end

    # The plan against the files under a directory. *missing* are planned
    # but not there, *extra* are there but not planned, both sorted by
    # path. *renamed* pairs an extra file with a missing job whose paths
    # differ only in url spelling (see `url_key`); each stays in its own
    # list as well, so the two lists are the plain set differences. *dir*
    # is the directory that was compared.
    record Diff, dir : String, missing : Array(Job), extra : Array(String), renamed : Array({String, Job}) do
      def empty? : Bool
        missing.empty? && extra.empty?
      end
    end

    # Compares the plan with the files under *dir* (the output directory
    # by default) without rendering anything. *ignore* holds globs that
    # drop files from both sides: a pattern without `/` must match one
    # path component, with `/` the whole relative path, and ending in `/`
    # a directory prefix. *strict* turns off the pairing of renames.
    def diff(dir : String = @output_dir, ignore : Array(String) = [] of String, strict : Bool = false) : Diff
      dir = dir.rstrip('/') unless dir == "/"
      planned = plan.reject { |j| ignored?(j.rel, ignore) }.sort_by!(&.rel)
      present = Set(String).new
      walk(dir, "") { |rel| present << rel unless ignored?(rel, ignore) }
      missing = planned.reject { |j| present.includes?(j.rel) }
      rels = planned.map(&.rel).to_set
      extra = present.reject { |r| rels.includes?(r) }.sort!
      renamed = [] of {String, Job}
      unless strict
        by_key = {} of String => Job
        missing.each { |j| by_key[url_key(j.rel)] ||= j }
        extra.each do |r|
          if j = by_key.delete(url_key(r))
            renamed << {r, j}
          end
        end
      end
      Diff.new(dir, missing, extra, renamed)
    end

    # Two output paths serve the same url when they differ only in case or
    # in how an html page is spelled: `foo/index.html` and `foo.html` both
    # answer `/foo`.
    private def url_key(rel : String) : String
      k = rel.downcase
      if k == "index.html" || k.ends_with?("/index.html")
        k[0...-"index.html".size].rstrip('/')
      elsif k == "index.htm" || k.ends_with?("/index.htm")
        k[0...-"index.htm".size].rstrip('/')
      else
        k.rchop(".html").rchop(".htm")
      end
    end

    # Yields the path of every file under *dir*, hidden ones included,
    # relative to it. Not a glob, so that *dir* may contain `[` or `*`.
    private def walk(dir : String, rel : String, &block : String ->)
      return unless Dir.exists?(dir)
      Dir.each_child(dir) do |name|
        path = File.join(dir, name)
        child = rel.empty? ? name : File.join(rel, name)
        if File.directory?(path)
          walk(path, child, &block)
        elsif File.file?(path)
          yield child
        end
      end
    end

    private def ignored?(rel : String, patterns : Array(String)) : Bool
      patterns.any? do |pat|
        if pat.ends_with?('/')
          rel.starts_with?(pat)
        elsif pat.includes?('/')
          File.match?(pat, rel)
        else
          rel.split('/').any? { |c| File.match?(pat, c) }
        end
      end
    end

    # ---- layouts ---------------------------------------------------------

    # The site's layouts first, then each theme's; the first file found for
    # a {dir, name, format} wins.
    private def index_layouts
      @site.config.layout_dirs.each do |dir|
        Files.list(dir).each do |rel|
          resolved = @registry.resolve(File.basename(rel))
          format = resolved.format || next
          rel_dir = File.dirname(rel)
          rel_dir = "" if rel_dir == "."
          key = {rel_dir, resolved.base, format}
          next if @layouts.has_key?(key)
          @layouts[key] = File.join(dir, rel)
          @layout_formats << format
        end
      end
    end

    private def layout_candidates(page : Page) : Array({String, String})
      names = [] of String
      if l = page.layout
        names << l
      end
      names << "home" if page.home?
      names << page.kind.to_s
      dirs = page.section.empty? ? [""] : [page.section, ""]
      names.flat_map { |n| dirs.map { |d| {d, n} } }
    end

    def find_layout(page : Page, format : String) : String?
      layout_candidates(page).each do |dir, base|
        if path = @layouts[{dir, base, format}]?
          return path
        end
      end
      nil
    end

    # ---- pages -----------------------------------------------------------

    private def process_variants(page : Page)
      page.clear_content
      page.variants.each do |v|
        ctx = Chain::Context.new(@site, @env, page, origin: v.source_path)
        page.set_content(v.format, @registry.process(v.body, v.resolved, ctx))
      end
    end

    # A page is rendered in every format one of its variants provides, plus
    # every format for which a layout matches its kind, narrowed by
    # `outputs` from front matter. Html list pages with `paginate` set are
    # rendered once per slice of their pages.
    private def plan_page(page : Page, jobs : Array(Job))
      formats = Set(String).new
      page.variants.each { |v| formats << v.format }
      @layout_formats.each { |f| formats << f if find_layout(page, f) }
      formats = Set{File.extname(page.url).lchop('.')} if page.file_url?
      if allowed = page.outputs
        formats = formats.select { |f| allowed.includes?(f) }.to_set
      end
      origin = page.variants.first?.try(&.source_path) || "#{page.kind} #{page.url}"
      has_variant = page.variants.map(&.format).to_set
      check_file_url(page, origin, formats, has_variant) if page.file_url?

      formats.each do |format|
        rel = page.output_path(format)
        layout = find_layout(page, format)
        unless layout
          jobs << body_job(rel, origin, page, format) if has_variant.includes?(format)
          next
        end

        per = page.paginate
        if format == "html" && per > 0 && page.pages.size > per
          slices = page.pages.each_slice(per).to_a
          slices.each_with_index do |slice, i|
            pg = Paginator.new(page, slice, i + 1, slices.size)
            jobs << layout_job(pg.output_path, origin, layout, page, format, pg)
          end
        else
          jobs << layout_job(rel, origin, layout, page, format, Paginator.new(page, page.pages, 1, 1))
        end
      end
    end

    # A file url leaves one format at most. Nothing would come out if that
    # has no source, and the page would be missing without a word.
    private def check_file_url(page : Page, origin : String, formats : Set(String), has_variant : Set(String))
      formats.each do |f|
        next if has_variant.includes?(f) || find_layout(page, f)
        raise Error.new("#{origin}: url #{page.url} names a file of format #{f}, which neither the page nor a layout provides")
      end
    end

    # Jobs are created through these helpers so that each proc closes over
    # its own parameters rather than over loop variables.
    private def body_job(rel : String, origin : String, page : Page, format : String) : Job
      Job.new(rel, origin, -> { body(page, format) })
    end

    private def layout_job(rel : String, origin : String, layout : String, page : Page, format : String, pg : Paginator) : Job
      Job.new(rel, origin, -> { render_layout(layout, page, body(page, format), pg) })
    end

    private def body(page : Page, format : String) : Bytes
      page.content?(format) || page.content?("html") || Bytes.empty
    end

    private def render_layout(path : String, page : Page, body : Bytes, paginator : Paginator) : Bytes
      process_layout(path, page, {
        "content"   => Crinja::Value.new(Crinja::SafeString.new(String.new(body))),
        "paginator" => Crinja::Value.new(paginator),
      })
    end

    private def process_layout(path : String, page : Page, vars : Hash(String, Crinja::Value)) : Bytes
      source = @layout_sources[path] ||= read(path)
      ctx = Chain::Context.new(@site, @env, page, vars, origin: path, reused: true)
      @registry.process(source, @registry.resolve(File.basename(path)), ctx)
    end

    # ---- aliases ---------------------------------------------------------

    # Each alias becomes a small redirect page. `layouts/alias.html.j2`, if
    # present, replaces the built-in one; it gets `page` (the target) and
    # `alias` (the old url).
    private def plan_aliases(page : Page, jobs : Array(Job))
      page.aliases.each { |a| jobs << alias_job(page, a) }
    end

    private def alias_job(page : Page, a : String) : Job
      rel = Page.tidy(a)
      rel = File.join(rel, "index.html") unless a.matches?(Page::FILE_EXTENSION)
      Job.new(rel, "alias #{a} of #{page.dir}", -> { render_alias(page, a) })
    end

    private def render_alias(page : Page, a : String) : Bytes
      if layout = @layouts[{"", "alias", "html"}]?
        pg = Paginator.new(page, page.pages, 1, 1)
        vars = {"alias" => Crinja::Value.new(a), "content" => Crinja::Value.new(""), "paginator" => Crinja::Value.new(pg)}
        process_layout(layout, page, vars)
      else
        alias_html(page).to_slice
      end
    end

    private def alias_html(page : Page) : String
      url = HTML.escape(page.url)
      title = HTML.escape(page.title)
      <<-HTML
        <!DOCTYPE html>
        <html><head><meta charset="utf-8"><title>#{title}</title>
        <link rel="canonical" href="#{HTML.escape(page.permalink)}">
        <meta http-equiv="refresh" content="0; url=#{url}"></head>
        <body><a href="#{url}">#{title}</a></body></html>

        HTML
    end

    # ---- resources and static files --------------------------------------

    private def plan_resource(r : Resource, jobs : Array(Job))
      jobs << resource_job(r)
    end

    private def resource_job(r : Resource) : Job
      target = File.join(r.page.output_dir, r.rel_path)
      if r.resolved.passthrough?
        Job.new(target, r.source_path, -> { read(r.source_path) })
      else
        Job.new(target, r.source_path, -> {
          ctx = Chain::Context.new(@site, @env, r.page, origin: r.source_path)
          @registry.process(read(r.source_path), r.resolved, ctx)
        })
      end
    end

    # Static files from the site and its themes go through the extension
    # chain like resources (most have no processor extension and are copied
    # verbatim). The site's copy of an output path wins over a theme's.
    # Files and directories whose name starts with `_` are private, such as
    # Sass partials, and are never output.
    private def plan_static(jobs : Array(Job))
      files = {} of String => Job
      @site.config.static_dirs.each do |dir|
        Files.list(dir, hidden: true).each do |rel|
          next if rel.split('/').any?(&.starts_with?('_'))
          resolved = @registry.resolve(File.basename(rel))
          target = File.join(File.dirname(rel), resolved.output_name).lchop("./")
          files[target] = static_job(target, File.join(dir, rel), resolved) unless files.has_key?(target)
        end
      end
      files.each_value { |j| jobs << j }
    end

    private def static_job(rel : String, path : String, resolved : Chain::Resolved) : Job
      if resolved.passthrough?
        Job.new(rel, path, -> { read(path) })
      else
        Job.new(rel, path, -> {
          ctx = Chain::Context.new(@site, @env, nil, origin: path)
          @registry.process(read(path), resolved, ctx)
        })
      end
    end

    # ---- output ----------------------------------------------------------

    private def read(path : String) : Bytes
      File.open(path, &.getb_to_end)
    end

    private def write(rel : String, content : Bytes)
      path = File.join(@output_dir, rel)
      info = File.info?(path)
      if info && info.file? && info.size == content.size && read(path) == content
        File.touch(path) if @touch
        @unchanged += 1
        return
      end
      make_dir(File.dirname(path))
      File.write(path, content)
      @changed += 1
    end

    private def make_dir(dir : String)
      Dir.mkdir_p(dir) if @made.add?(dir)
    end
  end
end
