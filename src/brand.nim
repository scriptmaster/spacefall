## Single-source branding & product metadata loader from spacefall.yaml (100% pure Nim).
## Compile-time constants are embedded via staticRead("../spacefall.yaml") so both
## the Spacefall app and the custom GDI+ Windows installer always match spacefall.yaml.

import std/[strutils, tables]

type
  BrandConfig* = object
    name*: string
    version*: string
    assetVersion*: string
    heroTaglineLine1*: string
    heroTaglineLine2*: string
    heroTagline*: string
    heroDescription*: string
    repoUrl*: string
    siteUrl*: string
    releaseAsset*: string
    heroYoutubeId*: string
    heroYoutubeStart*: string
    shareQuote*: string
    shareHashtags*: string

proc unquoteYamlScalar*(v: string): string =
  let s = v.strip()
  if s.len >= 2 and ((s[0] == '"' and s[^1] == '"') or (s[0] == '\'' and s[^1] == '\'')):
    return s[1 .. ^2].replace("\\\"", "\"").replace("\\\\", "\\")
  s

proc parseSimpleYaml*(content: string): Table[string, string] =
  result = initTable[string, string]()
  for rawLine in content.splitLines():
    let line = rawLine.strip()
    if line.len == 0 or line.startsWith("#"):
      continue
    let sep = line.find(':')
    if sep <= 0:
      continue
    let k = line[0 ..< sep].strip()
    let v = unquoteYamlScalar(line[sep + 1 .. ^1])
    if k.len > 0:
      result[k] = v

proc parseBrandConfig*(content: string): BrandConfig =
  let kv = parseSimpleYaml(content)
  result.name = kv.getOrDefault("name", "Spacefall")
  result.version = kv.getOrDefault("version", "0.3.0")
  result.assetVersion = kv.getOrDefault("asset_version", result.version)
  result.heroTaglineLine1 = kv.getOrDefault("hero_tagline_line1", "1FPS Skydive alternative")
  result.heroTaglineLine2 = kv.getOrDefault("hero_tagline_line2", "Windows-only Agent in 1.3 MB.")
  result.heroTagline = kv.getOrDefault("hero_tagline", result.heroTaglineLine1 & " — " & result.heroTaglineLine2)
  result.heroDescription = kv.getOrDefault("hero_description", "")
  result.repoUrl = kv.getOrDefault("repo_url", "https://github.com/scriptmaster/spacefall")
  result.siteUrl = kv.getOrDefault("site_url", "https://spacefall.emeraldai.cloud/")
  result.releaseAsset = kv.getOrDefault("release_asset", "spacefall-setup.exe")
  result.heroYoutubeId = kv.getOrDefault("hero_youtube_id", "dOoHArAzdug")
  result.heroYoutubeStart = kv.getOrDefault("hero_youtube_start", "18")
  result.shareQuote = kv.getOrDefault("share_quote", "Just dropped Spacefall — a 1.3 MB chromeless 1FPS Skydive alternative for Windows.")
  result.shareHashtags = kv.getOrDefault("share_hashtags", "#Spacefall #AIAgents #GeminiLive #AI #OpenSource #Windows")

const
  RawBrandYaml* = staticRead("../spacefall.yaml")
  Brand* = parseBrandConfig(RawBrandYaml)
  BrandName* = Brand.name
  BrandVersion* = Brand.version
  BrandAssetVersion* = Brand.assetVersion
  BrandHeroTaglineLine1* = Brand.heroTaglineLine1
  BrandHeroTaglineLine2* = Brand.heroTaglineLine2
  BrandHeroTagline* = Brand.heroTagline
  BrandHeroDescription* = Brand.heroDescription
  BrandRepoUrl* = Brand.repoUrl
  BrandSiteUrl* = Brand.siteUrl
  BrandReleaseAsset* = Brand.releaseAsset
  BrandHeroYoutubeId* = Brand.heroYoutubeId
  BrandHeroYoutubeStart* = Brand.heroYoutubeStart
  BrandShareQuote* = Brand.shareQuote
  BrandShareHashtags* = Brand.shareHashtags
