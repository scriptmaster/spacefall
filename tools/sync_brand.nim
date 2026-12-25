## 100% Pure-Nim Brand, Share Links & Metadata Sync Tool
## Reads spacefall.yaml and updates web/index.html marked regions (hero tagline, YouTube space-jump
## backdrop ID, 1-click LinkedIn/Reddit/X share jump URLs, GitHub star CTAs, and cache-busted assets)
## so editing spacefall.yaml automatically keeps the website, app, and custom GDI+ installer in lockstep.
##
## Usage:
##   nim c -r -d:release --nimcache:".nimcache_tools" -p:src tools/sync_brand.nim

import std/[os, strutils, uri]
import brand

proc htmlEscape(s: string): string =
  s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\"", "&quot;")

proc replaceMarkedBlock(doc: var string, markerName, replacement: string): bool =
  let openTag = "<!-- BRAND:" & markerName & " -->"
  let closeTag = "<!-- /BRAND:" & markerName & " -->"
  let i1 = doc.find(openTag)
  if i1 < 0: return false
  let i2 = doc.find(closeTag, i1 + openTag.len)
  if i2 < 0: return false
  doc = doc[0 ..< (i1 + openTag.len)] & replacement & doc[i2 .. ^1]
  true

proc replaceAssetVersion(doc: var string, newAssetVer: string) =
  var i = 0
  while true:
    let idx = doc.find("./assets/", i)
    if idx < 0: break
    let qIdx = doc.find("?v=", idx)
    let endQuote = doc.find('"', idx)
    if qIdx > idx and (endQuote < 0 or qIdx < endQuote):
      var vEnd = qIdx + 3
      while vEnd < doc.len and doc[vEnd] in {'0'..'9', '.', 'a'..'z', 'A'..'Z', '-', '_'}:
        inc vEnd
      doc = doc[0 ..< (qIdx + 3)] & newAssetVer & doc[vEnd .. ^1]
      i = qIdx + 3 + newAssetVer.len
    else:
      i = idx + 9

proc main() =
  let yamlPath = "spacefall.yaml"
  doAssert fileExists(yamlPath), "Missing " & yamlPath
  let cfg = parseBrandConfig(readFile(yamlPath))
  let htmlPath = "web" / "index.html"
  doAssert fileExists(htmlPath), "Missing " & htmlPath

  var html = readFile(htmlPath)
  let h1Html = htmlEscape(cfg.heroTaglineLine1) & "<br />" & htmlEscape(cfg.heroTaglineLine2)
  let dlUrl = cfg.repoUrl & "/releases/download/v" & cfg.version & "/" & cfg.releaseAsset
  let demoUrl = cfg.siteUrl.strip(leading = false, trailing = true, chars = {'/'}) & "/#demo"

  let fullLinkedInPost =
    cfg.shareQuote & "\n\n" &
    "Watch the live demo: " & demoUrl & "\n" &
    "Star on GitHub: " & cfg.repoUrl & "\n\n" &
    cfg.shareHashtags
  let liUrl = "https://www.linkedin.com/feed/?shareActive=true&text=" & encodeUrl(fullLinkedInPost, usePlus = false)

  let redditTitle = cfg.name & " v" & cfg.version & " — " & cfg.heroTagline & " (Open Source)"
  let redditBaseUrl = "https://www.reddit.com/submit?url=" & encodeUrl(demoUrl, usePlus = false) &
                      "&title=" & encodeUrl(redditTitle, usePlus = false)

  let xText = cfg.shareQuote & " " & demoUrl & " ⭐ " & cfg.repoUrl & " " & cfg.shareHashtags
  let xUrl = "https://twitter.com/intent/tweet?text=" & encodeUrl(xText, usePlus = false)

  let ytSrc = "https://www.youtube-nocookie.com/embed/" & cfg.heroYoutubeId &
              "?autoplay=1&mute=1&loop=1&playlist=" & cfg.heroYoutubeId &
              "&controls=0&showinfo=0&rel=0&modestbranding=1&iv_load_policy=3&playsinline=1&start=" & cfg.heroYoutubeStart
  let ytIframe = "<iframe class=\"hero-yt-frame\" src=\"" & htmlEscape(ytSrc) &
                 "\" title=\"Spacefall stratosphere jump background\" frameborder=\"0\" " &
                 "allow=\"autoplay; encrypted-media; picture-in-picture\" referrerpolicy=\"strict-origin-when-cross-origin\" tabindex=\"-1\"></iframe>"

  var updated = 0
  if replaceMarkedBlock(html, "HERO_H1", h1Html): inc updated
  if replaceMarkedBlock(html, "HERO_DESC", htmlEscape(cfg.heroDescription)): inc updated
  if replaceMarkedBlock(html, "VERSION_TAG", "v" & htmlEscape(cfg.version)): inc updated
  if replaceMarkedBlock(html, "DOWNLOAD_NAV", "<a class=\"nav-cta\" href=\"" & htmlEscape(dlUrl) & "\">Download v" & htmlEscape(cfg.version) & "</a>"): inc updated
  if replaceMarkedBlock(html, "DOWNLOAD_HERO", "<a class=\"btn btn-primary\" href=\"" & htmlEscape(dlUrl) & "\">&#11015; Download Windows Installer (v" & htmlEscape(cfg.version) & ")</a>"): inc updated
  if replaceMarkedBlock(html, "FOOTER_BRAND", "<span>" & htmlEscape(cfg.name.toUpperAscii()) & " v" & htmlEscape(cfg.version) & "</span>"): inc updated
  if replaceMarkedBlock(html, "HERO_YT_BG", ytIframe): inc updated
  if replaceMarkedBlock(html, "SHARE_PREVIEW_TEXT", htmlEscape(fullLinkedInPost).replace("\n", "<br />")): inc updated
  if replaceMarkedBlock(html, "SHARE_LINKEDIN_BTN",
    "<a class=\"btn btn-linkedin\" href=\"" & htmlEscape(liUrl) & "\" target=\"_blank\" rel=\"noopener\">in Share Video on LinkedIn (1-Click)</a>"): inc updated
  if replaceMarkedBlock(html, "SHARE_REDDIT_BTN",
    "<a class=\"btn btn-reddit\" href=\"" & htmlEscape(redditBaseUrl) & "\" target=\"_blank\" rel=\"noopener\">&#128640; Post to Reddit (1-Click)</a>"): inc updated
  if replaceMarkedBlock(html, "SHARE_X_BTN",
    "<a class=\"btn btn-secondary\" href=\"" & htmlEscape(xUrl) & "\" target=\"_blank\" rel=\"noopener\">&#120143; Share on X</a>"): inc updated
  if replaceMarkedBlock(html, "DEMO_SHARE_STRIP",
    "<a class=\"share-pill li\" href=\"" & htmlEscape(liUrl) & "\" target=\"_blank\" rel=\"noopener\">in Share Demo on LinkedIn</a>" &
    "<a class=\"share-pill rd\" href=\"" & htmlEscape(redditBaseUrl) & "\" target=\"_blank\" rel=\"noopener\">Post Demo on Reddit</a>" &
    "<a class=\"share-pill gh\" href=\"" & htmlEscape(cfg.repoUrl) & "\" target=\"_blank\" rel=\"noopener\">&#9733; Star on GitHub</a>"): inc updated

  # Subreddit 1-click links
  var subHtml = ""
  for sub in ["LocalLLaMA", "SideProject", "artificial", "windows", "OpenSource", "nim"]:
    let u = "https://www.reddit.com/r/" & sub & "/submit?url=" & encodeUrl(demoUrl, usePlus = false) &
            "&title=" & encodeUrl(redditTitle, usePlus = false)
    subHtml.add("<a class=\"sub-pill\" href=\"" & htmlEscape(u) & "\" target=\"_blank\" rel=\"noopener\">r/" & sub & "</a>")
  if replaceMarkedBlock(html, "REDDIT_SUBS", subHtml): inc updated

  replaceAssetVersion(html, cfg.assetVersion)
  writeFile(htmlPath, html)
  echo "SYNC_BRAND_OK: synced ", updated, " blocks + asset ?v=", cfg.assetVersion,
       " from spacefall.yaml -> ", htmlPath
  echo "  Hero Tagline: ", cfg.heroTaglineLine1, " / ", cfg.heroTaglineLine2
  echo "  Hero YouTube: https://youtu.be/", cfg.heroYoutubeId, "?t=", cfg.heroYoutubeStart

when isMainModule:
  main()
