import SwiftUI
import AVFoundation
import MediaPlayer

// MARK: - 音乐播放器（酷我音源，解析接口多路兜底自动切换）

struct Song: Codable, Identifiable, Hashable {
    var id: String          // 酷我歌曲 id
    var title: String
    var artist: String
    var album: String
    var artwork: String?    // 1080 封面 URL
    var duration: Double    // 秒，0 未知
    var albumId: String?    // 补封面用（排行榜接口不带图）
    var source: String? = nil       // 平台：kw/wy/tx/kg/mg/qs，nil=酷我
    var platformId: String? = nil   // 平台内歌曲 id（hash/mid 等）
    var rawId: String { platformId ?? id }
    var sourceName: String {
        switch source {
        case "wy": return "网易云"
        case "tx": return "QQ音乐"
        case "kg": return "酷狗"
        case "mg": return "咪咕"
        case "qs": return "汽水"
        case "au": return "Audius"
        default: return "酷我"
        }
    }
}

enum MusicQuality: String, CaseIterable {
    case standard = "128k"
    case exhigh = "320k"
    case lossless = "FLAC"
    /// 自动降级链：当前音质拿不到就往下试
    var fallbackChain: [MusicQuality] {
        switch self {
        case .lossless: return [.lossless, .exhigh, .standard]
        case .exhigh: return [.exhigh, .standard]
        case .standard: return [.standard]
        }
    }
    var nxinxzLevel: String {
        switch self {
        case .standard: return "standard"
        case .exhigh: return "exhigh"
        case .lossless: return "lossless"
        }
    }
    var nmobiBr: String {
        switch self {
        case .standard: return "128kmp3"
        case .exhigh: return "320kmp3"
        case .lossless: return "2000kflac"
        }
    }
}

struct LyricLine: Identifiable {
    let id = UUID()
    var time: Double
    var text: String
}

// MARK: 酷我接口

enum KuwoAPI {
    private static func getJSON(_ urlString: String, referer: String? = nil) async -> [String: Any]? {
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        if let referer { req.setValue(referer, forHTTPHeaderField: "Referer") }
        req.timeoutInterval = 12
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return obj
    }

    private static func decodeEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    private static func artworkURL(_ short: String?) -> String? {
        guard let short, let slash = short.firstIndex(of: "/") else { return nil }
        return "https://img4.kuwo.cn/star/albumcover/1080" + String(short[slash...])
    }

    static func search(_ keyword: String, page: Int = 0) async -> [Song] {
        var comps = URLComponents(string: "http://search.kuwo.cn/r.s")!
        comps.queryItems = [
            .init(name: "client", value: "kt"),
            .init(name: "all", value: keyword),
            .init(name: "pn", value: "\(page)"),
            .init(name: "rn", value: "30"),
            .init(name: "uid", value: "2574109560"),
            .init(name: "ver", value: "kwplayer_ar_8.5.4.2"),
            .init(name: "vipver", value: "1"),
            .init(name: "ft", value: "music"),
            .init(name: "cluster", value: "0"),
            .init(name: "strategy", value: "2012"),
            .init(name: "encoding", value: "utf8"),
            .init(name: "rformat", value: "json"),
            .init(name: "vermerge", value: "1"),
            .init(name: "mobi", value: "1"),
        ]
        guard let url = comps.url?.absoluteString,
              let json = await getJSON(url),
              let list = json["abslist"] as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let rid = item["MUSICRID"] as? String else { return nil }
            return Song(
                id: rid.replacingOccurrences(of: "MUSIC_", with: ""),
                title: decodeEntities(item["NAME"] as? String ?? ""),
                artist: decodeEntities(item["ARTIST"] as? String ?? ""),
                album: decodeEntities(item["ALBUM"] as? String ?? ""),
                artwork: artworkURL(item["web_albumpic_short"] as? String),
                duration: Double(item["DURATION"] as? String ?? "") ?? 0,
                albumId: item["ALBUMID"] as? String
            )
        }
    }

    /// 六平台聚合搜索（非常刀支持的平台）：并发搜、合并、按平台轮排
    static func searchAll(_ keyword: String) async -> [Song] {
        async let kw = search(keyword)
        async let wy = searchWy(keyword)
        async let tx = searchTx(keyword)
        async let kg = searchKg(keyword)
        async let mg = searchMg(keyword)
        async let qs = searchQs(keyword)
        let groups = await [kw, wy, tx, kg, mg, qs]
        var result: [Song] = []
        var seen = Set<String>()
        var round = 0
        while result.count < 90 {
            var added = false
            for group in groups where round < group.count {
                let song = group[round]
                let key = "\(song.source ?? "kw"):\(song.rawId)"
                if seen.insert(key).inserted { result.append(song); added = true }
            }
            if !added { break }
            round += 1
        }
        return result
    }

    private static func searchWy(_ keyword: String) async -> [Song] {
        var comps = URLComponents(string: "https://api.chksz.top/api/163_search")!
        comps.queryItems = [.init(name: "keyword", value: keyword), .init(name: "limit", value: "20")]
        guard let url = comps.url?.absoluteString,
              let json = await getJSON(url, referer: "https://cp.chksz.top/"),
              (json["code"] as? Int) == 200 else { return [] }
        let items: [[String: Any]]
        if let arr = json["data"] as? [[String: Any]] { items = arr }
        else if let data = json["data"] as? [String: Any] { items = data["songs"] as? [[String: Any]] ?? [] }
        else { items = [] }
        return items.compactMap { item in
            guard let sid = item["id"] else { return nil }
            let album = (item["album"] as? String)
                ?? ((item["album"] as? [String: Any])?["name"] as? String) ?? ""
            return Song(id: "wy:\(sid)", title: item["name"] as? String ?? "",
                        artist: item["artists"] as? String ?? "", album: album,
                        artwork: item["picUrl"] as? String,
                        duration: Double(item["duration"] as? Int ?? 0) / 1000,
                        source: "wy", platformId: "\(sid)")
        }
    }

    private static func searchTx(_ keyword: String) async -> [Song] {
        var comps = URLComponents(string: "https://c.y.qq.com/soso/fcgi-bin/client_search_cp")!
        comps.queryItems = [.init(name: "p", value: "1"), .init(name: "n", value: "20"),
                            .init(name: "w", value: keyword), .init(name: "format", value: "json")]
        guard let url = comps.url?.absoluteString,
              let json = await getJSON(url, referer: "https://y.qq.com"),
              let data = json["data"] as? [String: Any],
              let song = data["song"] as? [String: Any],
              let list = song["list"] as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let mid = item["songmid"] as? String else { return nil }
            let singers = (item["singer"] as? [[String: Any]] ?? [])
                .compactMap { $0["name"] as? String }.joined(separator: "/")
            let albumMid = item["albummid"] as? String ?? ""
            return Song(id: "tx:\(mid)", title: decodeEntities(item["songname"] as? String ?? ""),
                        artist: singers, album: item["albumname"] as? String ?? "",
                        artwork: albumMid.isEmpty ? nil
                            : "https://y.gtimg.cn/music/photo_new/T002R300x300M000\(albumMid).jpg",
                        duration: Double(item["interval"] as? Int ?? 0),
                        source: "tx", platformId: mid)
        }
    }

    private static func searchKg(_ keyword: String) async -> [Song] {
        var comps = URLComponents(string: "http://mobilecdn.kugou.com/api/v3/search/song")!
        comps.queryItems = [.init(name: "format", value: "json"), .init(name: "keyword", value: keyword),
                            .init(name: "page", value: "1"), .init(name: "pagesize", value: "20"),
                            .init(name: "showtype", value: "1")]
        guard let url = comps.url?.absoluteString,
              let json = await getJSON(url),
              let data = json["data"] as? [String: Any],
              let list = data["info"] as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let hash = item["hash"] as? String, !hash.isEmpty else { return nil }
            let img = (item["imgurl"] as? String ?? "")
                .replacingOccurrences(of: "{size}", with: "400")
            return Song(id: "kg:\(hash)", title: decodeEntities(item["songname"] as? String ?? ""),
                        artist: item["singername"] as? String ?? "",
                        album: item["album_name"] as? String ?? "",
                        artwork: img.isEmpty ? nil : img,
                        duration: Double(item["duration"] as? Int ?? 0),
                        source: "kg", platformId: hash)
        }
    }

    private static func searchMg(_ keyword: String) async -> [Song] {
        var result: [Song] = []
        for page in 1...3 {
            var comps = URLComponents(string: "https://api.xcvts.cn/api/music/migu")!
            comps.queryItems = [.init(name: "gm", value: keyword), .init(name: "n", value: "\(page)"),
                                .init(name: "num", value: "1"), .init(name: "type", value: "json")]
            guard let url = comps.url?.absoluteString,
                  let json = await getJSON(url),
                  (json["code"] as? Int) == 200,
                  let title = json["title"] as? String else { break }
            result.append(Song(id: "mg:\(keyword):\(page)", title: title,
                               artist: json["artist"] as? String ?? "",
                               album: json["album"] as? String ?? "",
                               artwork: json["cover"] as? String ?? json["picture"] as? String,
                               duration: 0, source: "mg",
                               platformId: json["id"] as? String ?? ""))
        }
        return result
    }

    private static func searchQs(_ keyword: String) async -> [Song] {
        var comps = URLComponents(string: "https://api-vehicle.volcengine.com/v2/search/type")!
        comps.queryItems = [.init(name: "keyword", value: keyword), .init(name: "search_type", value: "music"),
                            .init(name: "limit", value: "20"), .init(name: "real_offset", value: "0"),
                            .init(name: "search_source", value: "qishui")]
        guard let url = comps.url?.absoluteString,
              let json = await getJSON(url),
              let data = json["data"] as? [String: Any],
              let list = data["list"] as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let sid = item["item_id"] else { return nil }
            let author = (item["author_info"] as? [String: Any])?["name"] as? String ?? ""
            return Song(id: "qs:\(sid)", title: item["title"] as? String ?? "",
                        artist: author, album: "",
                        artwork: item["cover_url"] as? String,
                        duration: Double(item["duration"] as? Int ?? 0) / 1000,
                        source: "qs", platformId: "\(sid)")
        }
    }

    /// 各平台热歌榜（推荐/排行榜用）
    static func chartSongs(source: String) async -> [Song] {
        switch source {
        case "wy":
            guard let json = await getJSON("https://music.163.com/api/playlist/detail?id=3778678",
                                           referer: "https://music.163.com"),
                  let result = json["result"] as? [String: Any],
                  let tracks = result["tracks"] as? [[String: Any]] else { return [] }
            return tracks.prefix(50).compactMap { item in
                guard let sid = item["id"] else { return nil }
                let artists = (item["artists"] as? [[String: Any]] ?? [])
                    .compactMap { $0["name"] as? String }.joined(separator: "/")
                let album = item["album"] as? [String: Any]
                return Song(id: "wy:\(sid)", title: item["name"] as? String ?? "",
                            artist: artists, album: album?["name"] as? String ?? "",
                            artwork: album?["picUrl"] as? String,
                            duration: Double(item["duration"] as? Int ?? 0) / 1000,
                            source: "wy", platformId: "\(sid)")
            }
        case "tx":
            guard let json = await getJSON("https://c.y.qq.com/v8/fcg-bin/fcg_v8_toplist_cp.fcg?topid=26&format=json",
                                           referer: "https://y.qq.com"),
                  let list = json["songlist"] as? [[String: Any]] else { return [] }
            return list.prefix(50).compactMap { entry in
                guard let item = entry["data"] as? [String: Any],
                      let mid = item["songmid"] as? String else { return nil }
                let singers = (item["singer"] as? [[String: Any]] ?? [])
                    .compactMap { $0["name"] as? String }.joined(separator: "/")
                let albumMid = item["albummid"] as? String ?? ""
                return Song(id: "tx:\(mid)", title: decodeEntities(item["songname"] as? String ?? ""),
                            artist: singers, album: item["albumname"] as? String ?? "",
                            artwork: albumMid.isEmpty ? nil
                                : "https://y.gtimg.cn/music/photo_new/T002R300x300M000\(albumMid).jpg",
                            duration: Double(item["interval"] as? Int ?? 0),
                            source: "tx", platformId: mid)
            }
        case "kg":
            guard let json = await getJSON("http://mobilecdn.kugou.com/api/v3/rank/song?version=9108&ranktype=1&plat=0&pagesize=50&area_code=1&page=1&rankid=8888&with_res_tag=0&show_portrait_mv=1"),
                  let data = json["data"] as? [String: Any],
                  let list = data["info"] as? [[String: Any]] else { return [] }
            return list.compactMap { item in
                guard let hash = item["hash"] as? String, !hash.isEmpty else { return nil }
                let img = (item["imgurl"] as? String ?? "")
                    .replacingOccurrences(of: "{size}", with: "400")
                return Song(id: "kg:\(hash)", title: decodeEntities(item["songname"] as? String ?? ""),
                            artist: item["singername"] as? String ?? "",
                            album: item["album_name"] as? String ?? "",
                            artwork: img.isEmpty ? nil : img,
                            duration: Double(item["duration"] as? Int ?? 0),
                            source: "kg", platformId: hash)
            }
        case "mg":
            return await searchMg("热门歌曲")
        case "qs":
            return await searchQs("热门歌曲")
        case "au":
            // all-music 榜单：Audius trending
            guard let json = await getJSON("https://api.audius.co/v1/tracks/trending?app_name=rex-zagg&limit=50&offset=0"),
                  let list = json["data"] as? [[String: Any]] else { return [] }
            return list.compactMap { item in
                guard let tid = item["id"] as? String else { return nil }
                let user = item["user"] as? [String: Any]
                let art = item["artwork"] as? [String: Any]
                return Song(id: "au:\(tid)", title: item["title"] as? String ?? "",
                            artist: user?["name"] as? String ?? "",
                            album: item["genre"] as? String ?? "",
                            artwork: art?["480x480"] as? String,
                            duration: Double(item["duration"] as? Int ?? 0),
                            source: "au", platformId: tid)
            }
        default:
            let lists = await topLists()
            guard let first = lists.first else { return [] }
            return await topListSongs(first.id)
        }
    }

    struct TopList: Identifiable {
        var id: String
        var title: String
        var cover: String?
        var intro: String
    }

    static func topLists() async -> [TopList] {
        guard let json = await getJSON("http://wapi.kuwo.cn/api/pc/bang/list"),
              let groups = json["child"] as? [[String: Any]] else { return [] }
        var result: [TopList] = []
        for group in groups {
            for item in (group["child"] as? [[String: Any]] ?? []) {
                guard let sid = item["sourceid"] else { continue }
                result.append(TopList(
                    id: "\(sid)",
                    title: item["name"] as? String ?? "",
                    cover: (item["pic5"] as? String) ?? (item["pic2"] as? String) ?? (item["pic"] as? String),
                    intro: item["intro"] as? String ?? ""
                ))
            }
        }
        return result
    }

    static func topListSongs(_ listId: String) async -> [Song] {
        var comps = URLComponents(string: "http://kbangserver.kuwo.cn/ksong.s")!
        comps.queryItems = [
            .init(name: "from", value: "pc"), .init(name: "fmt", value: "json"),
            .init(name: "pn", value: "0"), .init(name: "rn", value: "80"),
            .init(name: "type", value: "bang"), .init(name: "data", value: "content"),
            .init(name: "id", value: listId), .init(name: "show_copyright_off", value: "0"),
            .init(name: "pcmp4", value: "1"), .init(name: "isbang", value: "1"),
            .init(name: "userid", value: "0"), .init(name: "httpStatus", value: "1"),
        ]
        guard let url = comps.url?.absoluteString,
              let json = await getJSON(url),
              let list = json["musiclist"] as? [[String: Any]] else { return [] }
        var songs: [Song] = list.compactMap { item in
            guard let sid = item["id"] else { return nil }
            return Song(
                id: "\(sid)",
                title: decodeEntities(item["name"] as? String ?? ""),
                artist: decodeEntities(item["artist"] as? String ?? ""),
                album: decodeEntities(item["album"] as? String ?? ""),
                artwork: artworkURL(item["albumpic"] as? String),
                duration: Double(item["duration"] as? String ?? "") ?? 0,
                albumId: item["albumid"] as? String
            )
        }
        // 排行榜接口不带封面：按专辑 ID 并发补图（同专辑只查一次）
        let albumIds = Array(Set(songs.compactMap { $0.artwork == nil ? $0.albumId : nil }))
        var covers: [String: String] = [:]
        await withTaskGroup(of: (String, String?).self) { group in
            for albumId in albumIds {
                group.addTask { (albumId, await albumArtwork(albumId: albumId)) }
            }
            for await (albumId, cover) in group {
                if let cover { covers[albumId] = cover }
            }
        }
        for i in songs.indices where songs[i].artwork == nil {
            if let albumId = songs[i].albumId { songs[i].artwork = covers[albumId] }
        }
        return songs
    }

    /// 按专辑 ID 查封面（albuminfo 接口的 pic 字段拼 1080 图）
    static func albumArtwork(albumId: String) async -> String? {
        var comps = URLComponents(string: "http://search.kuwo.cn/r.s")!
        comps.queryItems = [
            .init(name: "pn", value: "0"), .init(name: "rn", value: "1"),
            .init(name: "albumid", value: albumId), .init(name: "stype", value: "albuminfo"),
            .init(name: "sortby", value: "0"), .init(name: "alflac", value: "1"),
            .init(name: "show_copyright_off", value: "1"), .init(name: "pcmp4", value: "1"),
            .init(name: "encoding", value: "utf8"), .init(name: "plat", value: "pc"),
            .init(name: "thost", value: "search.kuwo.cn"), .init(name: "vipver", value: "MUSIC_9.1.1.2_BCS2"),
            .init(name: "devid", value: "38668888"), .init(name: "newver", value: "1"),
            .init(name: "pcjson", value: "1"),
        ]
        guard let url = comps.url?.absoluteString,
              let json = await getJSON(url) else { return nil }
        return artworkURL(json["pic"] as? String)
    }

    static func lyrics(song: Song) async -> [LyricLine] {
        switch song.source ?? "kw" {
        case "qs":
            if let lines = await qishuiLyrics(songId: song.rawId), !lines.isEmpty { return lines }
        case "wy":
            if let lines = await wyLyrics(songId: song.rawId), !lines.isEmpty { return lines }
        case "kw":
            return await kuwoLyrics(songId: song.rawId)
        default:
            break
        }
        // 其他平台：去酷我搜同名歌拿歌词兜底
        let results = await search("\(song.title) \(song.artist)")
        if let match = results.first {
            return await kuwoLyrics(songId: match.rawId)
        }
        return []
    }

    private static func parseLRC(_ raw: String) -> [LyricLine] {
        var result: [LyricLine] = []
        for line in raw.split(separator: "\n") {
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { continue }
            let stamp = line[line.index(after: line.startIndex)..<close]
            let parts = stamp.split(separator: ":")
            guard parts.count == 2, let min = Double(parts[0]), let sec = Double(parts[1]) else { continue }
            let text = String(line[line.index(after: close)...])
                .trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { result.append(LyricLine(time: min * 60 + sec, text: text)) }
        }
        return result.sorted { $0.time < $1.time }
    }

    private static func wyLyrics(songId: String) async -> [LyricLine]? {
        guard let json = await getJSON("https://music.163.com/api/song/lyric?id=\(songId)&lv=1&kv=1&tv=-1",
                                       referer: "https://music.163.com"),
              let lrc = json["lrc"] as? [String: Any],
              let raw = lrc["lyric"] as? String else { return nil }
        return parseLRC(raw)
    }

    private static func qishuiLyrics(songId: String) async -> [LyricLine]? {
        guard let json = await getJSON("https://api.qishui.com/luna/h5/track?track_id=\(songId)"),
              let lyric = json["lyric"] as? [String: Any],
              let raw = lyric["content"] as? String else { return nil }
        var result: [LyricLine] = []
        for line in raw.split(separator: "\n") {
            // KRC: [startMs,duration]text<...>
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { continue }
            let stamp = line[line.index(after: line.startIndex)..<close]
            guard let startMs = Double(stamp.split(separator: ",").first ?? "") else { continue }
            var text = String(line[line.index(after: close)...])
            while let lt = text.firstIndex(of: "<"), let gt = text.firstIndex(of: ">"), lt < gt {
                text.removeSubrange(lt...gt)
            }
            text = text.trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { result.append(LyricLine(time: startMs / 1000, text: text)) }
        }
        return result.sorted { $0.time < $1.time }
    }

    private static func kuwoLyrics(songId: String) async -> [LyricLine] {
        guard let json = await getJSON("http://m.kuwo.cn/newh5/singles/songinfoandlrc?musicId=\(songId)&httpStatus=1"),
              let data = json["data"] as? [String: Any],
              let list = data["lrclist"] as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let t = Double(item["time"] as? String ?? ""),
                  let text = item["lineLyric"] as? String, !text.isEmpty else { return nil }
            return LyricLine(time: t, text: decodeEntities(text))
        }.sorted { $0.time < $1.time }
    }

    // MARK: 直链解析（多路兜底）
    // 顺序：裤佬 nxinxz → 海棠 POST → 酷我官方 nmobi。
    // 每路按音质降级链试；返回 (直链, 实际音质, 接口名)。

    /// 音源采用「非常刀」(Mac-XK/KMusic) 各平台回退链，逐家试、音质自动降级。
    static func resolve(song: Song, quality: MusicQuality) async -> (url: URL, quality: MusicQuality, source: String)? {
        await resolveCandidates(song: song, quality: quality).first
    }

    /// 全部候选直链（逐接口逐音质收集，播放层逐个验时长，30 秒试听自动跳过）
    static func resolveCandidates(song: Song, quality: MusicQuality) async -> [(url: URL, quality: MusicQuality, source: String)] {
        var out: [(url: URL, quality: MusicQuality, source: String)] = []
        for q in quality.fallbackChain {
            let providers: [(String, () async -> URL?)]
            switch song.source ?? "kw" {
            case "wy":
                providers = [
                    ("自有源", { await resolveOwn(channel: "wy", songId: song.rawId, quality: q) }),
                    ("海棠", { await resolveHaitangWy(songId: song.rawId) }),
                    ("CHKSZ", { await resolveChksz(songId: song.rawId, quality: q) }),
                    ("星海", { await resolveXinghai(platform: "netease", songId: song.rawId, quality: q) }),
                    ("溯音163", { await resolveSuyin163(songId: song.rawId) }),
                    ("长青", { await resolveTemplate(changqing["wy"]!, song: song, quality: q) }),
                    ("念心", { await resolveTemplate(nianxin["wy"]!, song: song, quality: q) }),
                ]
            case "tx":
                providers = [
                    ("自有源", { await resolveOwn(channel: "tx", songId: song.rawId, quality: q) }),
                    ("Tang", { await resolveTang(mid: song.rawId, quality: q) }),
                    ("溯音QQ", { await resolveSuyinQQ(song: song, quality: q) }),
                    ("星海", { await resolveXinghai(platform: "tencent", songId: song.rawId, quality: q) }),
                    ("长青", { await resolveTemplate(changqing["tx"]!, song: song, quality: q) }),
                    ("念心", { await resolveTemplate(nianxin["tx"]!, song: song, quality: q) }),
                ]
            case "kg":
                providers = [
                    ("自有源", { await resolveOwn(channel: "kg", songId: song.rawId, quality: q) }),
                    ("星海", { await resolveXinghai(platform: "kugou", songId: song.rawId, quality: q) }),
                    ("长青", { await resolveTemplate(changqing["kg"]!, song: song, quality: q) }),
                    ("念心", { await resolveTemplate(nianxin["kg"]!, song: song, quality: q) }),
                ]
            case "mg":
                providers = [
                    ("自有源", { await resolveOwn(channel: "mg", songId: song.rawId, quality: q) }),
                    ("星海", { await resolveXinghai(platform: "migu", songId: song.rawId, quality: q) }),
                    ("溯音咪咕", { await resolveSuyinMg(song: song) }),
                    ("长青", { await resolveTemplate(changqing["mg"]!, song: song, quality: q) }),
                    ("念心", { await resolveTemplate(nianxin["mg"]!, song: song, quality: q) }),
                ]
            case "qs":
                providers = [
                    ("汽水H5", { await resolveQishui(songId: song.rawId) }),
                ]
            case "au":
                providers = [
                    ("Audius", { URL(string: "https://api.audius.co/v1/tracks/\(song.rawId)/stream?app_name=musicdl") }),
                ]
            default:
                providers = [
                    ("自有源", { await resolveOwn(channel: "kw", songId: song.rawId, quality: q) }),
                    ("海棠", { await resolveHaitangKw(songId: song.rawId) }),
                    ("念心", { await resolveTemplate(nianxin["kw"]!, song: song, quality: q) }),
                    ("溯音酷我", { await resolveSuyinKw(song: song, quality: q) }),
                    ("长青", { await resolveTemplate(changqing["kw"]!, song: song, quality: q) }),
                    ("星海", { await resolveXinghai(platform: "kuwo", songId: song.rawId, quality: q) }),
                ]
            }
            for (name, provider) in providers {
                if let url = await provider(), !out.contains(where: { $0.url == url }) {
                    out.append((url, q, name))
                    if out.count >= 6 { return out }
                }
            }
            if !out.isEmpty { break }
        }
        return out
    }

    private static let changqing: [String: String] = [
        "tx": "http://175.27.166.236/kgqq/qq.php?type=mp3&id={id}&level={level}",
        "wy": "http://175.27.166.236/wy/wy.php?type=mp3&id={id}&level={level}",
        "kw": "https://musicapi.haitangw.net/music/kw.php?type=mp3&id={id}&level={level}",
        "kg": "https://music.haitangw.cc/kgqq/kg.php?type=mp3&id={id}&level={level}",
        "mg": "https://music.haitangw.cc/musicapi/mg.php?type=mp3&id={id}&level={level}",
    ]
    private static let nianxin: [String: String] = [
        "tx": "https://music.nxinxz.com/kgqq/tx.php?id={id}&level={level}&type=mp3",
        "wy": "http://music.nxinxz.com/wy.php?id={id}&level={level}&type=mp3",
        "kw": "https://music.nxinxz.com/kw.php?id={id}&level={level}&type=mp3",
        "kg": "https://music.nxinxz.com/kgqq/kg.php?id={id}&level={level}&type=mp3",
        "mg": "https://music.nxinxz.com/mg.php?id={id}&level={level}&type=mp3",
    ]

    /// 星海 gdstudio：types=url&source=&id=&br=
    private static func resolveXinghai(platform: String, songId: String, quality: MusicQuality) async -> URL? {
        guard !songId.isEmpty else { return nil }
        let br: String
        switch quality {
        case .standard: br = "128"
        case .exhigh: br = "320"
        case .lossless: br = "740"
        }
        let s = "https://music-api.gdstudio.xyz/api.php?use_xbridge3=true&loader_name=forest&need_sec_link=1&sec_link_scene=im&theme=light&types=url&source=\(platform)&id=\(songId)&br=\(br)"
        guard let json = await getJSON(s),
              let u = json["url"] as? String, u.hasPrefix("http") else { return nil }
        return URL(string: u)
    }

    /// CHKSZ 网易云
    private static func resolveChksz(songId: String, quality: MusicQuality) async -> URL? {
        let s = "https://api.chksz.top/api/163_music?id=\(songId)&level=\(quality.nxinxzLevel)"
        guard let json = await getJSON(s, referer: "https://cp.chksz.top/"),
              (json["code"] as? Int) == 200,
              let data = json["data"] as? [String: Any],
              let u = data["url"] as? String, u.hasPrefix("http") else { return nil }
        return URL(string: u)
    }

    /// 溯音163
    private static func resolveSuyin163(songId: String) async -> URL? {
        guard let json = await getJSON("https://oiapi.net/api/Music_163?id=\(songId)") else { return nil }
        if let data = json["data"] as? [String: Any],
           let u = data["url"] as? String, u.hasPrefix("http") { return URL(string: u) }
        if let arr = json["data"] as? [[String: Any]], let first = arr.first,
           let u = first["url"] as? String, u.hasPrefix("http") { return URL(string: u) }
        return nil
    }

    /// 溯音QQ（key 为非常刀脚本公开值）
    private static func resolveSuyinQQ(song: Song, quality: MusicQuality) async -> URL? {
        let br: Int
        switch quality {
        case .standard: br = 7
        case .exhigh: br = 5
        case .lossless: br = 4
        }
        let key = "oiapi-ef6133b7-ac2f-dc7d-878c-d3e207a82575"
        let s = "https://oiapi.net/api/QQ_Music?key=\(key)&type=json&br=\(br)&n=1&mid=\(song.rawId)"
        guard let json = await getJSON(s),
              let data = json["data"] as? [String: Any] else { return nil }
        if let u = data["music"] as? String, u.hasPrefix("http") { return URL(string: u) }
        if let u = data["url"] as? String, u.hasPrefix("http") { return URL(string: u) }
        return nil
    }

    /// 溯音酷我 oiapi：按歌名+歌手搜索，校验匹配才用
    private static func resolveSuyinKw(song: Song, quality: MusicQuality) async -> URL? {
        let br: Int
        switch quality {
        case .standard: br = 7
        case .exhigh: br = 5
        case .lossless: br = 1
        }
        var comps = URLComponents(string: "https://oiapi.net/api/Kuwo")!
        comps.queryItems = [
            .init(name: "msg", value: "\(song.title) \(song.artist)"),
            .init(name: "n", value: "1"),
            .init(name: "br", value: "\(br)"),
        ]
        guard let url = comps.url?.absoluteString,
              let json = await getJSON(url) else { return nil }
        // oiapi 返回 data 为文本：歌名：X&歌手\n歌手：Y\n音乐链接：http...
        if let text = json["data"] as? String {
            guard text.contains(song.title),
                  let range = text.range(of: "音乐链接：") else { return nil }
            let rest = String(text[range.upperBound...])
            let link = rest.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
            return link.hasPrefix("http") ? URL(string: link) : nil
        }
        guard let data = json["data"] as? [String: Any],
              let u = data["url"] as? String, u.hasPrefix("http") else { return nil }
        let name = (data["song"] as? String ?? "").lowercased()
        let singer = (data["singer"] as? String ?? "").lowercased()
        guard name.contains(song.title.lowercased())
                || song.title.lowercased().contains(name),
              singer.isEmpty || singer.contains(song.artist.lowercased())
                || song.artist.lowercased().contains(singer)
        else { return nil }
        return URL(string: u)
    }

    /// 溯音咪咕（搜索式）
    private static func resolveSuyinMg(song: Song) async -> URL? {
        var comps = URLComponents(string: "https://api.xcvts.cn/api/music/migu")!
        comps.queryItems = [
            .init(name: "gm", value: "\(song.title) \(song.artist)"),
            .init(name: "n", value: "1"), .init(name: "num", value: "1"),
            .init(name: "type", value: "json"),
        ]
        guard let url = comps.url?.absoluteString,
              let json = await getJSON(url),
              (json["code"] as? Int) == 200,
              let u = json["music_url"] as? String, u.hasPrefix("http") else { return nil }
        return URL(string: u)
    }

    /// 汽水 H5 直链
    private static func resolveQishui(songId: String) async -> URL? {
        guard let json = await getJSON("https://api.qishui.com/luna/h5/track?track_id=\(songId)"),
              let player = json["track_player"] as? [String: Any],
              let model = player["video_model"] as? String,
              let data = model.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["video_list"] as? [[String: Any]],
              let first = list.first,
              let u = first["main_url"] as? String, u.hasPrefix("http") else { return nil }
        return URL(string: u)
    }

    /// 模板接口（长青/念心）：先 Range 探活，通了直接用模板地址
    /// （AVPlayer 跟随 302 到 CDN）；不通再按 JSON 取 url。
    /// 绝不能先 getJSON——那会把整首歌当 JSON 全量下载到超时。
    private static func resolveTemplate(_ template: String, song: Song, quality: MusicQuality) async -> URL? {
        let urlString = template
            .replacingOccurrences(of: "{id}", with: song.rawId)
            .replacingOccurrences(of: "{level}", with: quality.nxinxzLevel)
        guard let url = URL(string: urlString) else { return nil }
        if await probe(url) { return url }
        if let json = await getJSON(urlString) {
            if let u = json["url"] as? String, u.hasPrefix("http") { return URL(string: u) }
            if let data = json["data"] as? [String: Any],
               let u = data["url"] as? String, u.hasPrefix("http") { return URL(string: u) }
        }
        return nil
    }

    /// Range 探活：只要 1 字节，跟随重定向后 200/206 且是音频才算通
    private static func probe(_ url: URL) async -> Bool {
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        guard let (_, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              [200, 206].contains(http.statusCode) else { return false }
        let type = http.value(forHTTPHeaderField: "Content-Type") ?? ""
        return type.contains("audio") || type.contains("octet-stream")
    }


    /// 自有域名五平台聚合音源（music.698668.xyz，Cloudflare Worker）
    private static func resolveOwn(channel: String, songId: String, quality: MusicQuality) async -> URL? {
        let q = quality == .lossless ? "flac" : quality.rawValue
        guard let json = await getJSON("https://music.698668.xyz/v1/channels/\(channel)/tracks/\(channel)_\(songId)/stream?quality=\(q)"),
              let s = json["url"] as? String, s.hasPrefix("http") else { return nil }
        return URL(string: s)
    }

    private static func resolveHaitang(songId: String, level: String) async -> URL? {
        guard let url = URL(string: "https://musicserver.haitangw.cc/v1/music/resolve-url") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "source": "kw", "rid": songId, "level": level,
        ])
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let inner = json["data"] as? [String: Any],
              let s = inner["url"] as? String, let u = URL(string: s), s.hasPrefix("http")
        else { return nil }
        return u
    }

    /// all-music 抓包接口（2026-12-12 实测通）：海棠酷我 / 网易换源 / Tang QQ
    private static func resolveHaitangKw(songId: String) async -> URL? {
        guard let json = await getJSON("https://musicapi.haitangw.net/music/kw.php?id=\(songId)&level=hq&type=json"),
              let inner = json["data"] as? [String: Any],
              let s = inner["url"] as? String, s.hasPrefix("http") else { return nil }
        return URL(string: s)
    }

    private static func resolveHaitangWy(songId: String) async -> URL? {
        guard let json = await getJSON("https://musicapi.haitangw.net/music/wy_song_kw.php?id=\(songId)&level=hq"),
              let inner = json["data"] as? [String: Any],
              let s = inner["url"] as? String, s.hasPrefix("http") else { return nil }
        return URL(string: s)
    }

    private static func resolveTang(mid: String, quality: MusicQuality) async -> URL? {
        guard let json = await getJSON("https://tang.api.s01s.cn/music_open_api.php?mid=\(mid)&type=json")
        else { return nil }
        let keys = quality == .lossless
            ? ["song_play_url_sq", "song_play_url_hq", "song_play_url"]
            : ["song_play_url_hq", "song_play_url", "song_play_url_standard"]
        for k in keys {
            if let s = json[k] as? String, s.hasPrefix("http") { return URL(string: s) }
        }
        return nil
    }

    private static func resolveNmobi(songId: String, quality: MusicQuality) async -> URL? {
        let s = "http://nmobi.kuwo.cn/mobi.s?f=web&user=0&source=kwplayerhd_ar_1.1.4.5_tianbao_T1A_qirui.apk&type=convert_url_with_sign&rid=\(songId)&br=\(quality.nmobiBr)"
        guard let json = await getJSON(s),
              let inner = json["data"] as? [String: Any],
              let u = inner["url"] as? String, u.hasPrefix("http")
        else { return nil }
        return URL(string: u)
    }
}

// MARK: - 播放器

@MainActor
final class MusicPlayer: ObservableObject {
    static let shared = MusicPlayer()

    @Published var queue: [Song] = []
    @Published var currentIndex: Int = -1
    @Published var isPlaying = false
    @Published var isLoading = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var lyrics: [LyricLine] = []
    @Published var actualQuality: MusicQuality?
    @Published var actualSource: String = ""
    @Published var errorText: String?
    @Published var shuffle = false
    @Published var repeatOne = false
    @Published var favorites: [Song] = [] {
        didSet { saveFavorites() }
    }
    @AppStorage("app.musicQuality") var qualityRaw = MusicQuality.exhigh.rawValue
    var quality: MusicQuality { MusicQuality(rawValue: qualityRaw) ?? .exhigh }

    var current: Song? {
        queue.indices.contains(currentIndex) ? queue[currentIndex] : nil
    }
    var hasCurrent: Bool { current != nil }

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var failObserver: NSObjectProtocol?
    private var stallObserver: NSObjectProtocol?
    private var playToken = 0
    private var retryCount = 0
    private var lastLyricIndex = -2
    private var nowPlayingArtwork: MPMediaItemArtwork?
    private var lastNowPlayingSync: Double = -10

    private init() {
        if let data = UserDefaults.standard.data(forKey: "app.musicFavorites"),
           let list = try? JSONDecoder().decode([Song].self, from: data) {
            favorites = list
        }
        setupRemoteCommands()
    }

    private func saveFavorites() {
        if let data = try? JSONEncoder().encode(favorites) {
            UserDefaults.standard.set(data, forKey: "app.musicFavorites")
        }
    }

    func isFavorite(_ song: Song) -> Bool { favorites.contains { $0.id == song.id } }

    func toggleFavorite(_ song: Song) {
        if isFavorite(song) {
            favorites.removeAll { $0.id == song.id }
        } else {
            favorites.insert(song, at: 0)
        }
    }

    func play(songs: [Song], startAt index: Int) {
        queue = songs
        playIndex(index)
    }

    func playIndex(_ index: Int) {
        guard queue.indices.contains(index) else { return }
        currentIndex = index
        retryCount = 0
        Task { await loadCurrent(resumeAt: 0) }
    }

    /// 解析直链并播放；失败自动换接口/降音质（resolve 内部已排队），
    /// 播放中途失败由 fail/stall 观察者触发重解析续播。
    private func loadCurrent(resumeAt: Double) async {
        guard let song = current else { return }
        playToken += 1
        let token = playToken
        isLoading = true
        errorText = nil
        lyrics = []
        lastLyricIndex = -2
        nowPlayingArtwork = nil
        currentTime = resumeAt
        duration = song.duration
        Task { [song] in
            let lines = await KuwoAPI.lyrics(song: song)
            if token == playToken { lyrics = lines; lastLyricIndex = -2; updateNowPlaying() }
        }
        if song.artwork == nil {
            Task { [song] in
                var cover: String?
                if let albumId = song.albumId {
                    cover = await KuwoAPI.albumArtwork(albumId: albumId)
                }
                if cover == nil {
                    let results = await KuwoAPI.search("\(song.title) \(song.artist)")
                    cover = results.first { $0.id == song.id }?.artwork ?? results.first?.artwork
                }
                if let cover, token == playToken, queue.indices.contains(currentIndex) {
                    queue[currentIndex].artwork = cover
                    updateNowPlaying()
                }
            }
        }
        var candidates = await KuwoAPI.resolveCandidates(song: song, quality: quality)
        var resolved: (url: URL, quality: MusicQuality, source: String)?
        for cand in candidates {
            if await Self.isFullTrack(cand.url, expected: song.duration) { resolved = cand; break }
        }
        if resolved == nil {
            // 本平台没直链/只有试听：跨平台搜同一首歌再解析
            let others = await KuwoAPI.searchAll("\(song.title) \(song.artist)")
                .filter { $0.source != song.source && $0.title == song.title }
            for alt in others.prefix(4) {
                candidates = await KuwoAPI.resolveCandidates(song: alt, quality: quality)
                for cand in candidates {
                    if await Self.isFullTrack(cand.url, expected: max(song.duration, alt.duration)) {
                        resolved = (cand.url, cand.quality, "\(alt.sourceName)·\(cand.source)")
                        break
                    }
                }
                if resolved != nil { break }
            }
        }
        guard let resolved else {
            if token == playToken {
                isLoading = false
                errorText = "这首歌暂时播不了，接口都没返回直链"
                isPlaying = false
            }
            return
        }
        guard token == playToken else { return }
        actualQuality = resolved.quality
        actualSource = resolved.source

        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)

        let item = AVPlayerItem(url: resolved.url)
        if player == nil {
            player = AVPlayer(playerItem: item)
            addTimeObserver()
        } else {
            player?.replaceCurrentItem(with: item)
        }
        observeItem(item)
        if resumeAt > 1 {
            await player?.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 600))
        }
        player?.play()
        isPlaying = true
        isLoading = false
        updateNowPlaying()
    }

    /// 验直链时长：30 秒试听片段判不合格（期望时长未知时 <45 秒也跳过）
    private static func isFullTrack(_ url: URL, expected: Double) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let d = try? await asset.load(.duration).seconds, d.isFinite, d > 0 else { return true }
        if expected > 60 { return d > expected * 0.6 }
        return d >= 45
    }

    private func addTimeObserver() {
        timeObserver = player?.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                self.currentTime = time.seconds.isFinite ? time.seconds : 0
                if let d = self.player?.currentItem?.duration.seconds, d.isFinite, d > 0 {
                    self.duration = d
                }
                let idx = self.lyricIndex(at: self.currentTime)
                if idx != self.lastLyricIndex
                    || abs(self.currentTime - self.lastNowPlayingSync) >= 5 {
                    self.lastLyricIndex = idx
                    self.lastNowPlayingSync = self.currentTime
                    self.updateNowPlaying()
                }
            }
        }
    }

    private func observeItem(_ item: AVPlayerItem) {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
        if let stallObserver { NotificationCenter.default.removeObserver(stallObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleEnded() }
        }
        failObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleFailure() }
        }
        stallObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemPlaybackStalled, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                // 卡顿先等 6 秒，还没恢复就换源续播
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                guard let self, self.isPlaying,
                      self.player?.currentItem?.isPlaybackLikelyToKeepUp == false else { return }
                self.handleFailure()
            }
        }
    }

    private func handleEnded() {
        if repeatOne {
            Task { await loadCurrent(resumeAt: 0) }
        } else {
            next(auto: true)
        }
    }

    /// 播放失败：自动换源重解析，从当前进度续播，最多 2 次
    private func handleFailure() {
        guard hasCurrent else { return }
        if retryCount < 2 {
            retryCount += 1
            let resume = currentTime
            Task { await loadCurrent(resumeAt: resume) }
        } else {
            isPlaying = false
            errorText = "播放中断，换源也没救回来"
        }
    }

    func togglePlay() {
        guard hasCurrent else { return }
        if isPlaying {
            player?.pause()
            isPlaying = false
        } else {
            try? AVAudioSession.sharedInstance().setActive(true)
            player?.play()
            isPlaying = true
        }
        updateNowPlaying()
    }

    func next(auto: Bool = false) {
        guard !queue.isEmpty else { return }
        if shuffle, queue.count > 1 {
            var idx = currentIndex
            while idx == currentIndex { idx = Int.random(in: queue.indices) }
            playIndex(idx)
        } else if currentIndex + 1 < queue.count {
            playIndex(currentIndex + 1)
        } else if auto {
            isPlaying = false
        } else {
            playIndex(0)
        }
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if currentTime > 3 {
            seek(to: 0)
        } else if currentIndex > 0 {
            playIndex(currentIndex - 1)
        } else {
            playIndex(queue.count - 1)
        }
    }

    func seek(to seconds: Double) {
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        currentTime = seconds
    }

    func stop() {
        playToken += 1
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        isPlaying = false
        queue = []
        currentIndex = -1
        currentTime = 0
        duration = 0
        lyrics = []
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    func setQuality(_ q: MusicQuality) {
        qualityRaw = q.rawValue
        if hasCurrent {
            let resume = currentTime
            retryCount = 0
            Task { await loadCurrent(resumeAt: resume) }
        }
    }

    // MARK: 锁屏 / 控制中心

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in if self?.isPlaying == false { self?.togglePlay() } }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in if self?.isPlaying == true { self?.togglePlay() } }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            if let e = event as? MPChangePlaybackPositionCommandEvent {
                Task { @MainActor in self?.seek(to: e.positionTime) }
            }
            return .success
        }
    }

    func lyricIndex(at time: Double) -> Int {
        var idx = -1
        for (i, line) in lyrics.enumerated() where line.time <= time { idx = i }
        return idx
    }

    private func updateNowPlaying() {
        guard let song = current else { return }
        // 锁屏歌词：iOS 无官方歌词接口，把当前歌词行写进副标题实时更新
        let idx = lyricIndex(at: currentTime)
        let lyricText = lyrics.indices.contains(idx) ? lyrics[idx].text : nil
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyArtist: lyricText ?? song.artist,
            MPMediaItemPropertyAlbumTitle: lyricText == nil ? song.album : "\(song.artist) · \(song.album)",
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let nowPlayingArtwork { info[MPMediaItemPropertyArtwork] = nowPlayingArtwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        if let artwork = song.artwork, let url = URL(string: artwork) {
            Task.detached {
                guard let (data, _) = try? await URLSession.shared.data(from: url),
                      let image = UIImage(data: data) else { return }
                await MainActor.run {
                    self.nowPlayingArtwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                    self.updateNowPlaying()
                }
            }
        }
    }
}

// MARK: - 封面图

struct SongArtwork: View {
    var urlString: String?
    var size: CGFloat
    var cornerRadius: CGFloat

    var body: some View {
        Group {
            if let urlString, let url = URL(string: urlString) {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0x3A5A9C), Color(hex: 0x7D9FD4)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Image(systemName: "music.note")
                .foregroundStyle(.white.opacity(0.85))
        }
    }
}

// MARK: - 音乐主页

struct MusicHomeView: View {
    @ObservedObject private var player = MusicPlayer.shared
    @State private var keyword = ""
    @State private var tab = 0   // 0 推荐 1 排行榜 2 收藏
    @State private var recommendSongs: [Song] = []
    @State private var topLists: [KuwoAPI.TopList] = []
    @State private var searchResults: [Song] = []
    @State private var searching = false
    @State private var openedList: KuwoAPI.TopList?
    @State private var openedSongs: [Song] = []
    @State private var showPlayer = false
    @State private var chartPlatform = "kw"
    @State private var chartSongsCache: [String: [Song]] = [:]

    var body: some View {
        VStack(spacing: 12) {
            searchBar
            if !searchResults.isEmpty || searching {
                songList(searchResults, emptyText: searching ? "搜索中…" : "没搜到")
            } else {
                tabBar
                switch tab {
                case 0:
                    songList(recommendSongs, emptyText: "加载推荐中…")
                case 1:
                    chartPlatformBar
                    if chartPlatform == "kw" {
                        if let openedList {
                            openedListView(openedList)
                        } else {
                            topListGrid
                        }
                    } else {
                        songList(chartSongsCache[chartPlatform] ?? [], emptyText: "加载热歌榜中…")
                    }
                default:
                    songList(player.favorites, emptyText: "还没有收藏，点歌曲右侧的 ♡ 收藏")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .task { await loadInitial() }
        .sheet(isPresented: $showPlayer) { PlayerView() }
        .onChange(of: player.currentIndex) { _, _ in
            if player.hasCurrent { showPlayer = true }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Color.dimText)
            TextField("搜歌名、歌手、专辑", text: $keyword)
                .foregroundStyle(Color.softWhite)
                .submitLabel(.search)
                .onSubmit { Task { await doSearch() } }
            if !keyword.isEmpty {
                Button {
                    keyword = ""
                    searchResults = []
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.dimText)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frostedPanel(radius: 999)
    }

    private var tabBar: some View {
        HStack(spacing: 8) {
            ForEach(Array(["推荐", "排行榜", "收藏"].enumerated()), id: \.offset) { idx, title in
                Button {
                    tab = idx
                    openedList = nil
                } label: {
                    Text(title)
                        .font(.system(size: 13, weight: tab == idx ? .semibold : .regular))
                        .foregroundStyle(tab == idx ? Color.bg1 : Color.softWhite)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 7)
                        .background(tab == idx ? Color.softWhite : Color.tile, in: Capsule())
                }
                .buttonStyle(PressableButtonStyle())
            }
            Spacer()
            qualityMenu
        }
    }

    private var qualityMenu: some View {
        Menu {
            ForEach(MusicQuality.allCases, id: \.self) { q in
                Button {
                    player.setQuality(q)
                } label: {
                    Label(q.rawValue, systemImage: player.quality == q ? "checkmark" : "")
                }
            }
        } label: {
            Text("音质 \(player.quality.rawValue)")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.titanium)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(Color.tile, in: Capsule())
        }
    }

    private func songList(_ songs: [Song], emptyText: String) -> some View {
        Group {
            if songs.isEmpty {
                VStack {
                    Spacer()
                    Text(emptyText)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.dimText)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(songs.enumerated()), id: \.element.id) { idx, song in
                            songRow(song) { player.play(songs: songs, startAt: idx) }
                        }
                    }
                    .padding(.bottom, 24)
                }
            }
        }
    }

    private func songRow(_ song: Song, action: @escaping () -> Void) -> some View {
        let isCurrent = player.current?.id == song.id
        return HStack(spacing: 11) {
            SongArtwork(urlString: song.artwork, size: 44, cornerRadius: 11)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isCurrent ? Color(hex: 0x4DA3FF) : Color.softWhite)
                    .lineLimit(1)
                Text(song.album.isEmpty ? song.artist : "\(song.artist) · \(song.album)")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dimText)
                    .lineLimit(1)
            }
            Spacer()
            Text(song.sourceName)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Color.dimText)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .overlay(Capsule().stroke(Color.hairline, lineWidth: 1))
            if isCurrent && player.isPlaying {
                Image(systemName: "waveform")
                    .foregroundStyle(Color(hex: 0x4DA3FF))
            }
            Button {
                player.toggleFavorite(song)
            } label: {
                Image(systemName: player.isFavorite(song) ? "heart.fill" : "heart")
                    .foregroundStyle(player.isFavorite(song) ? Color.redSoft : Color.dimText)
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(PressableButtonStyle())
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(isCurrent ? Color.tile : Color.clear, in: RoundedRectangle(cornerRadius: 14))
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .onTapGesture { action() }
    }

    private var chartPlatformBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach([("kw", "酷我"), ("wy", "网易云"), ("tx", "QQ音乐"),
                         ("kg", "酷狗"), ("mg", "咪咕"), ("qs", "汽水"), ("au", "Audius")], id: \.0) { code, name in
                    Button {
                        chartPlatform = code
                        openedList = nil
                        if code != "kw", chartSongsCache[code] == nil {
                            Task { chartSongsCache[code] = await KuwoAPI.chartSongs(source: code) }
                        }
                    } label: {
                        Text(name)
                            .font(.system(size: 12, weight: chartPlatform == code ? .semibold : .regular))
                            .foregroundStyle(chartPlatform == code ? Color.bg1 : Color.softWhite)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 6)
                            .background(chartPlatform == code ? Color.softWhite : Color.tile, in: Capsule())
                    }
                    .buttonStyle(PressableButtonStyle())
                }
            }
        }
    }

    private var topListGrid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                ForEach(topLists) { list in
                    Button {
                        openedList = list
                        openedSongs = []
                        Task { openedSongs = await KuwoAPI.topListSongs(list.id) }
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            SongArtwork(urlString: list.cover, size: 64, cornerRadius: 14)
                            Text(list.title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Color.softWhite)
                                .lineLimit(1)
                            Text(list.intro)
                                .font(.system(size: 11))
                                .foregroundStyle(Color.dimText)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .frostedPanel(radius: 18)
                    }
                    .buttonStyle(PressableButtonStyle())
                }
            }
            .padding(.bottom, 24)
        }
    }

    private func openedListView(_ list: KuwoAPI.TopList) -> some View {
        VStack(spacing: 8) {
            HStack {
                Button {
                    openedList = nil
                } label: {
                    Label(list.title, systemImage: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.softWhite)
                }
                Spacer()
            }
            songList(openedSongs, emptyText: "加载中…")
        }
    }

    private func loadInitial() async {
        if topLists.isEmpty {
            topLists = await KuwoAPI.topLists()
        }
        if recommendSongs.isEmpty {
            // 推荐：六平台热歌榜混合轮排，不再只有酷我
            async let kw = KuwoAPI.chartSongs(source: "kw")
            async let wy = KuwoAPI.chartSongs(source: "wy")
            async let tx = KuwoAPI.chartSongs(source: "tx")
            async let kg = KuwoAPI.chartSongs(source: "kg")
            async let mg = KuwoAPI.chartSongs(source: "mg")
            async let qs = KuwoAPI.chartSongs(source: "qs")
            let groups = await [kw, wy, tx, kg, mg, qs]
            var mixed: [Song] = []
            var round = 0
            while mixed.count < 60 {
                var added = false
                for group in groups where round < group.count {
                    mixed.append(group[round]); added = true
                }
                if !added { break }
                round += 1
            }
            recommendSongs = mixed
        }
    }

    private func doSearch() async {
        let kw = keyword.trimmingCharacters(in: .whitespaces)
        guard !kw.isEmpty else { return }
        searching = true
        searchResults = await KuwoAPI.searchAll(kw)
        searching = false
    }
}

// MARK: - CD 播放页

struct PlayerView: View {
    @ObservedObject private var player = MusicPlayer.shared
    @Environment(\.dismiss) private var dismiss
    @State private var rotation: Double = 0
    @State private var scrubbing: Double?

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0x101C3A), Color(hex: 0x1D2F57), Color(hex: 0x0B1226)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 12)
                cdDisc
                Spacer(minLength: 16)
                titleBlock
                lyricBlock
                Spacer(minLength: 16)
                progressBlock
                controls
                Spacer(minLength: 20)
            }
            .padding(.horizontal, 24)
        }
        .onReceive(Timer.publish(every: 1.0 / 30.0, on: .main, in: .common).autoconnect()) { _ in
            if player.isPlaying { rotation += 360.0 / 14.0 / 30.0 }
        }
    }

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 40, height: 40)
            }
            Spacer()
            Menu {
                ForEach(MusicQuality.allCases, id: \.self) { q in
                    Button { player.setQuality(q) } label: {
                        Label(q.rawValue, systemImage: player.quality == q ? "checkmark" : "")
                    }
                }
            } label: {
                Text(sourceText)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.white.opacity(0.14), in: Capsule())
            }
            Spacer()
            Color.clear.frame(width: 40, height: 40)
        }
    }

    private var sourceText: String {
        if player.isLoading { return "解析中…" }
        let q = player.actualQuality?.rawValue ?? player.quality.rawValue
        let platform = player.current?.sourceName ?? "酷我"
        return player.actualSource.isEmpty ? "\(platform) · \(q)" : "\(platform) · \(q) · \(player.actualSource)"
    }

    private var cdDisc: some View {
        ZStack {
            Circle()
                .fill(Color(hex: 0x141419))
                .overlay(
                    ForEach(0..<9, id: \.self) { i in
                        Circle()
                            .stroke(.white.opacity(0.05), lineWidth: 1)
                            .padding(CGFloat(i) * 7)
                    }
                )
                .shadow(color: .black.opacity(0.5), radius: 24, y: 14)
            SongArtwork(urlString: player.current?.artwork, size: 168, cornerRadius: 84)
            Circle()
                .fill(Color(hex: 0x0B1226))
                .frame(width: 26, height: 26)
                .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 3))
        }
        .frame(width: 254, height: 254)
        .rotationEffect(.degrees(rotation))
    }

    private var titleBlock: some View {
        VStack(spacing: 4) {
            Text(player.current?.title ?? "")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
            if let error = player.errorText {
                Text(error)
                    .font(.system(size: 12))
                    .foregroundStyle(Color(hex: 0xFF9A8A))
            }
        }
    }

    private var subtitle: String {
        guard let song = player.current else { return "" }
        return song.album.isEmpty ? song.artist : "\(song.artist) · \(song.album)"
    }

    private var currentLyricIndex: Int {
        let t = player.currentTime
        var idx = -1
        for (i, line) in player.lyrics.enumerated() where line.time <= t { idx = i }
        return idx
    }

    private var lyricBlock: some View {
        VStack(spacing: 6) {
            ForEach(-1...1, id: \.self) { offset in
                let idx = currentLyricIndex + offset
                Text(player.lyrics.indices.contains(idx) ? player.lyrics[idx].text : " ")
                    .font(.system(size: offset == 0 ? 15 : 13, weight: offset == 0 ? .semibold : .regular))
                    .foregroundStyle(.white.opacity(offset == 0 ? 1 : 0.45))
                    .lineLimit(1)
                    .frame(height: 22)
            }
        }
        .padding(.top, 16)
        .animation(.easeInOut(duration: 0.25), value: currentLyricIndex)
    }

    private var progressBlock: some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { scrubbing ?? player.currentTime },
                    set: { scrubbing = $0 }
                ),
                in: 0...max(player.duration, 1),
                onEditingChanged: { editing in
                    if !editing, let value = scrubbing {
                        player.seek(to: value)
                        scrubbing = nil
                    }
                }
            )
            .tint(.white)
            HStack {
                Text(timeText(scrubbing ?? player.currentTime))
                Spacer()
                Text(timeText(player.duration))
            }
            .font(.system(size: 11))
            .foregroundStyle(.white.opacity(0.65))
        }
    }

    private func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let s = Int(seconds)
        return "\(s / 60):\(String(format: "%02d", s % 60))"
    }

    private var controls: some View {
        HStack {
            Button { player.shuffle.toggle() } label: {
                Image(systemName: "shuffle")
                    .foregroundStyle(player.shuffle ? Color(hex: 0x4DA3FF) : .white.opacity(0.8))
                    .frame(width: 44, height: 44)
            }
            Spacer()
            Button { player.previous() } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
            }
            Spacer()
            Button { player.togglePlay() } label: {
                ZStack {
                    Circle().fill(.white).frame(width: 64, height: 64)
                    if player.isLoading {
                        ProgressView().tint(Color(hex: 0x16264D))
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(Color(hex: 0x16264D))
                    }
                }
            }
            Spacer()
            Button { player.next() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
            }
            Spacer()
            Button {
                if let song = player.current { player.toggleFavorite(song) }
            } label: {
                Image(systemName: (player.current.map { player.isFavorite($0) } ?? false) ? "heart.fill" : "heart")
                    .foregroundStyle((player.current.map { player.isFavorite($0) } ?? false) ? Color.redSoft : .white.opacity(0.8))
                    .frame(width: 44, height: 44)
            }
        }
        .padding(.top, 10)
    }
}

// MARK: - 首页播放胶囊（切歌 / 暂停，点开播放页，左滑关闭）

struct MusicCapsuleView: View {
    @ObservedObject private var player = MusicPlayer.shared
    @State private var showPlayer = false
    @State private var chartPlatform = "kw"
    @State private var chartSongsCache: [String: [Song]] = [:]
    @State private var rotation: Double = 0
    @State private var dragX: CGFloat = 0

    var body: some View {
        HStack(spacing: 10) {
            SongArtwork(urlString: player.current?.artwork, size: 34, cornerRadius: 17)
                .rotationEffect(.degrees(rotation))
            VStack(alignment: .leading, spacing: 1) {
                Text(player.current?.title ?? "")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.softWhite)
                    .lineLimit(1)
                Text(player.current?.artist ?? "")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.dimText)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button { player.previous() } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(Color.softWhite)
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(PressableButtonStyle())
            Button { player.togglePlay() } label: {
                ZStack {
                    Circle().fill(Color.softWhite).frame(width: 38, height: 38)
                    if player.isLoading {
                        ProgressView().tint(Color.bg1).scaleEffect(0.8)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(Color.bg1)
                    }
                }
            }
            .buttonStyle(PressableButtonStyle())
            Button { player.next() } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(Color.softWhite)
                    .frame(width: 36, height: 36)
            }
            .buttonStyle(PressableButtonStyle())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frostedPanel(radius: 999)
        .offset(x: dragX)
        .opacity(1 - Double(min(abs(dragX) / 160, 0.7)))
        .gesture(
            DragGesture(minimumDistance: 24)
                .onChanged { value in
                    if value.translation.width < 0 { dragX = value.translation.width }
                }
                .onEnded { value in
                    if value.translation.width < -90 {
                        player.stop()
                    }
                    withAnimation(.spring(duration: 0.3)) { dragX = 0 }
                }
        )
        .onTapGesture { showPlayer = true }
        .sheet(isPresented: $showPlayer) { PlayerView() }
        .onReceive(Timer.publish(every: 1.0 / 30.0, on: .main, in: .common).autoconnect()) { _ in
            if player.isPlaying { rotation += 360.0 / 14.0 / 30.0 }
        }
    }
}
