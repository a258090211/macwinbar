import ApplicationServices
import Cocoa
import IOKit.hidsystem
import SwiftUI

// MARK: - Synced Lyrics Models & Parser

struct LyricsLine: Equatable, Identifiable {
    let id: Int
    let time: Double
    let text: String
}

enum LRCParser {
    static func parse(_ raw: String) -> [LyricsLine] {
        var entries: [(Double, String)] = []
        let pattern = #"\[(\d{1,2}):(\d{2})(?:[\.:](\d{1,3}))?\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        for line in raw.components(separatedBy: .newlines) {
            let nsLine = line as NSString
            let fullRange = NSRange(location: 0, length: nsLine.length)
            let matches = regex.matches(in: line, range: fullRange)
            guard !matches.isEmpty else { continue }

            let textStart = matches.last!.range.location + matches.last!.range.length
            let text = nsLine.substring(from: textStart).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }

            for m in matches {
                let minStr = nsLine.substring(with: m.range(at: 1))
                let secStr = nsLine.substring(with: m.range(at: 2))
                var frac: Double = 0
                if m.range(at: 3).location != NSNotFound {
                    let fStr = nsLine.substring(with: m.range(at: 3))
                    if let fVal = Double(fStr) {
                        frac = fStr.count == 3 ? fVal / 1000.0 : fVal / 100.0
                    }
                }
                if let mins = Double(minStr), let secs = Double(secStr) {
                    entries.append((mins * 60.0 + secs + frac, text))
                }
            }
        }
        entries.sort { $0.0 < $1.0 }
        return entries.enumerated().map { LyricsLine(id: $0.offset, time: $0.element.0, text: $0.element.1) }
    }

    static func activeIndex(in lines: [LyricsLine], at time: Double) -> Int? {
        guard !lines.isEmpty else { return nil }
        var low = 0
        var high = lines.count - 1
        var answer: Int? = nil
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].time <= time + 0.15 {
                answer = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return answer
    }
}

private struct QQSearchResponse: Decodable {
    struct DataBlock: Decodable {
        struct SongBlock: Decodable {
            struct Song: Decodable {
                struct Singer: Decodable {
                    let name: String?
                }
                let songmid: String?
                let songname: String?
                let interval: Double?
                let singer: [Singer]?
            }
            let list: [Song]?
        }
        let song: SongBlock?
    }
    let data: DataBlock?
}

private struct QQLyricResponse: Decodable {
    let lyric: String?
}

private struct LRCLibRecord: Decodable {
    let trackName: String?
    let artistName: String?
    let syncedLyrics: String?
    let plainLyrics: String?
    let duration: Double?
}

private struct NetEaseSearchResponse: Decodable {
    struct Result: Decodable {
        struct Song: Decodable {
            struct Artist: Decodable {
                let name: String?
            }
            let id: Int
            let name: String?
            let duration: Double?
            let artists: [Artist]?
        }
        let songs: [Song]?
    }
    let result: Result?
}

private struct NetEaseLyricResponse: Decodable {
    struct LRCBlock: Decodable {
        let lyric: String?
    }
    let lrc: LRCBlock?
}

struct LyricsFetchResult {
    let lines: [LyricsLine]
    let synced: Bool
    let duration: Double
    let source: String
}

private final class LyricsCacheStore {
    static let shared = LyricsCacheStore()
    private var memory: [String: LyricsFetchResult] = [:]
    private let cacheDir: URL?

    private init() {
        if let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let dir = base.appendingPathComponent("WindowBar/lyrics_v2", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            cacheDir = dir
        } else {
            cacheDir = nil
        }
    }

    private func diskURL(for key: String) -> URL? {
        guard let cacheDir else { return nil }
        let safe = key.replacingOccurrences(of: "[^a-zA-Z0-9\\u4e00-\\u9fa5_-]", with: "_", options: .regularExpression)
        let trimmed = String(safe.prefix(120))
        return cacheDir.appendingPathComponent("\(trimmed).lrc")
    }

    private static func inferredDuration(from lines: [LyricsLine], fallback: Double) -> Double {
        if fallback > 1 { return fallback }
        if let lastTime = lines.last?.time, lastTime > 1 {
            return lastTime + 12
        }
        return 0
    }

    private static func cleanedTitle(_ title: String) -> String {
        QQMusicParser.cleanedTrackTitle(title)
    }

    private static func primaryArtist(_ artist: String) -> String {
        for sep in ["/", "、", "&", ",", " feat. ", " ft. "] {
            if let range = artist.range(of: sep, options: .caseInsensitive) {
                let first = String(artist[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !first.isEmpty { return first }
            }
        }
        return artist.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }

    func fetch(title: String, artist: String, duration: Double, forceRefresh: Bool = false, completion: @escaping (LyricsFetchResult) -> Void) {
        let key = "\(title.lowercased())|\(artist.lowercased())"
        if forceRefresh {
            memory.removeValue(forKey: key)
            if let url = diskURL(for: key) { try? FileManager.default.removeItem(at: url) }
        } else {
            if let cached = memory[key] {
                completion(cached)
                return
            }
            if let url = diskURL(for: key), let raw = try? String(contentsOf: url, encoding: .utf8), !raw.isEmpty {
                var source = "本地缓存"
                var body = raw
                if raw.hasPrefix("#source:") {
                    if let nl = raw.firstIndex(of: "\n") {
                        source = String(raw[raw.index(raw.startIndex, offsetBy: 8)..<nl]).trimmingCharacters(in: .whitespacesAndNewlines)
                        body = String(raw[raw.index(after: nl)...])
                    }
                }
                let parsed = LRCParser.parse(body)
                if !parsed.isEmpty {
                    let res = LyricsFetchResult(lines: parsed, synced: true, duration: Self.inferredDuration(from: parsed, fallback: duration), source: source)
                    memory[key] = res
                    completion(res)
                    return
                }
                let plain = body.components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .enumerated()
                    .map { LyricsLine(id: $0.offset, time: 0, text: $0.element) }
                if !plain.isEmpty {
                    let res = LyricsFetchResult(lines: plain, synced: false, duration: duration, source: source)
                    memory[key] = res
                    completion(res)
                    return
                }
            }
        }

        let cleanTitle = Self.cleanedTitle(title)
        let targetTitle = cleanTitle.isEmpty ? title : cleanTitle
        let cleanArtist = Self.primaryArtist(artist)

        // Priority 1: QQ Music public lyric API (most accurate for QQ Music catalog & Chinese/cover tracks)
        fetchQQMusicLyrics(key: key, title: targetTitle, fullArtist: artist, primaryArtist: cleanArtist, fallbackDuration: duration) { [weak self] qqRes in
            if let qqRes, !qqRes.lines.isEmpty {
                completion(qqRes)
                return
            }
            // Priority 2: NetEase Cloud Music public lyric API
            self?.fetchNetEaseFallback(key: key, title: targetTitle, fullArtist: artist, primaryArtist: cleanArtist, fallbackDuration: duration) { neRes in
                if let neRes, !neRes.lines.isEmpty {
                    completion(neRes)
                    return
                }
                // Priority 3: lrclib.net (strict artist matching)
                self?.fetchLRCLib(key: key, title: targetTitle, fullArtist: artist, primaryArtist: cleanArtist, fallbackDuration: duration, completion: completion)
            }
        }
    }

    private func fetchQQMusicLyrics(
        key: String,
        title: String,
        fullArtist: String,
        primaryArtist: String,
        fallbackDuration: Double,
        completion: @escaping (LyricsFetchResult?) -> Void
    ) {
        let query = primaryArtist.isEmpty ? title : "\(title) \(primaryArtist)"
        var comps = URLComponents(string: "https://c.y.qq.com/soso/fcgi-bin/client_search_cp")!
        comps.queryItems = [
            URLQueryItem(name: "p", value: "1"),
            URLQueryItem(name: "n", value: "6"),
            URLQueryItem(name: "w", value: query),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = comps.url else { completion(nil); return }
        var req = URLRequest(url: url, timeoutInterval: 7)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")

        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let self, let data,
                  let resp = try? JSONDecoder().decode(QQSearchResponse.self, from: data),
                  let songs = resp.data?.song?.list, !songs.isEmpty else {
                completion(nil)
                return
            }

            let matched = songs.compactMap { song -> (song: QQSearchResponse.DataBlock.SongBlock.Song, score: Int)? in
                guard let mid = song.songmid, !mid.isEmpty else { return nil }
                let candTitle = song.songname ?? ""
                let candArtist = (song.singer?.compactMap(\.name).joined(separator: " / ")) ?? ""
                guard QQMusicParser.titleMatches(target: title, candidate: candTitle),
                      QQMusicParser.artistMatches(target: fullArtist, candidate: candArtist) else {
                    return nil
                }
                var sc = 50
                if Self.cleanedTitle(candTitle).caseInsensitiveCompare(title) == .orderedSame { sc += 40 }
                if !primaryArtist.isEmpty && candArtist.localizedCaseInsensitiveContains(primaryArtist) { sc += 30 }
                if fallbackDuration > 1, let dur = song.interval, dur > 1 {
                    let diff = abs(dur - fallbackDuration)
                    if diff <= 3 { sc += 25 } else if diff <= 10 { sc += 10 } else if diff > 40 { sc -= 20 }
                }
                return (song, sc)
            }.max(by: { $0.score < $1.score })?.song

            guard let best = matched, let mid = best.songmid else {
                completion(nil)
                return
            }

            var lComps = URLComponents(string: "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg")!
            lComps.queryItems = [
                URLQueryItem(name: "songmid", value: mid),
                URLQueryItem(name: "format", value: "json"),
                URLQueryItem(name: "nobase64", value: "1")
            ]
            guard let lURL = lComps.url else { completion(nil); return }
            var lReq = URLRequest(url: lURL, timeoutInterval: 7)
            lReq.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
            lReq.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")

            let bestDur = (best.interval ?? 0) > 1 ? (best.interval ?? 0) : fallbackDuration
            URLSession.shared.dataTask(with: lReq) { [weak self] lData, _, _ in
                guard let self, let lData,
                      let lResp = try? JSONDecoder().decode(QQLyricResponse.self, from: lData),
                      let rawEncoded = lResp.lyric, !rawEncoded.isEmpty else {
                    completion(nil)
                    return
                }
                let raw = Self.decodeHTMLEntities(rawEncoded)
                let parsed = LRCParser.parse(raw)
                if !parsed.isEmpty {
                    let res = LyricsFetchResult(lines: parsed, synced: true, duration: Self.inferredDuration(from: parsed, fallback: bestDur), source: "QQ音乐")
                    self.save(key: key, source: "QQ音乐", raw: raw, result: res)
                    completion(res)
                    return
                }
                completion(nil)
            }.resume()
        }.resume()
    }

    private func fetchLRCLib(
        key: String,
        title: String,
        fullArtist: String,
        primaryArtist: String,
        fallbackDuration: Double,
        completion: @escaping (LyricsFetchResult) -> Void
    ) {
        var comps = URLComponents(string: "https://lrclib.net/api/get")!
        var items = [URLQueryItem(name: "track_name", value: title)]
        if !primaryArtist.isEmpty { items.append(URLQueryItem(name: "artist_name", value: primaryArtist)) }
        if fallbackDuration > 1 { items.append(URLQueryItem(name: "duration", value: "\(Int(round(fallbackDuration)))")) }
        comps.queryItems = items

        guard let reqURL = comps.url else {
            completion(LyricsFetchResult(lines: [], synced: false, duration: fallbackDuration, source: ""))
            return
        }
        var req = URLRequest(url: reqURL, timeoutInterval: 7)
        req.setValue("WindowBar/0.13 (macOS)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { [weak self] data, response, _ in
            if let http = response as? HTTPURLResponse, http.statusCode == 200,
               let data, let rec = try? JSONDecoder().decode(LRCLibRecord.self, from: data),
               let res = self?.decodeAndSave(key: key, record: rec, fallbackDuration: fallbackDuration) {
                completion(res)
                return
            }
            let queries = Self.buildSearchQueries(title: title, artist: fullArtist)
            self?.searchFallback(
                key: key,
                title: title,
                fullArtist: fullArtist,
                primaryArtist: primaryArtist,
                queries: queries,
                index: 0,
                fallbackDuration: fallbackDuration,
                completion: completion
            )
        }.resume()
    }

    private static func buildSearchQueries(title: String, artist: String) -> [String] {
        var result: [String] = []
        let cleanT = cleanedTitle(title)
        let cleanA = primaryArtist(artist)
        let primary = cleanA.isEmpty ? cleanT : "\(cleanT) \(cleanA)"
        if !primary.isEmpty { result.append(primary) }
        if !artist.isEmpty && artist.lowercased() != cleanA.lowercased() {
            let full = "\(cleanT) \(artist)"
            if !result.contains(where: { $0.caseInsensitiveCompare(full) == .orderedSame }) {
                result.append(full)
            }
        }
        return result
    }

    private func decodeAndSave(key: String, record: LRCLibRecord, fallbackDuration: Double) -> LyricsFetchResult? {
        let recDur = record.duration ?? 0
        let bestDur = recDur > 1 ? recDur : fallbackDuration
        if let synced = record.syncedLyrics, !synced.isEmpty {
            let parsed = LRCParser.parse(synced)
            if !parsed.isEmpty {
                let res = LyricsFetchResult(lines: parsed, synced: true, duration: Self.inferredDuration(from: parsed, fallback: bestDur), source: "LRCLib")
                save(key: key, source: "LRCLib", raw: synced, result: res)
                return res
            }
        }
        if let plain = record.plainLyrics, !plain.isEmpty {
            let lines = plain.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .enumerated()
                .map { LyricsLine(id: $0.offset, time: 0, text: $0.element) }
            if !lines.isEmpty {
                let res = LyricsFetchResult(lines: lines, synced: false, duration: bestDur, source: "LRCLib")
                save(key: key, source: "LRCLib", raw: plain, result: res)
                return res
            }
        }
        return nil
    }

    private static func scoreRecord(_ rec: LRCLibRecord, title: String, fullArtist: String, primaryArtist: String, fallbackDuration: Double) -> Int? {
        guard !(rec.syncedLyrics ?? "").isEmpty || !(rec.plainLyrics ?? "").isEmpty else { return nil }
        guard QQMusicParser.titleMatches(target: title, candidate: rec.trackName ?? ""),
              QQMusicParser.artistMatches(target: fullArtist, candidate: rec.artistName ?? "") else {
            return nil
        }

        var score = !(rec.syncedLyrics ?? "").isEmpty ? 100 : 20
        let recT = Self.cleanedTitle(rec.trackName ?? "").lowercased()
        if recT == title.lowercased() { score += 50 }
        let recA = (rec.artistName ?? "").lowercased()
        if !primaryArtist.isEmpty && (recA == primaryArtist.lowercased() || recA.contains(primaryArtist.lowercased())) {
            score += 40
        }
        if fallbackDuration > 1, let dur = rec.duration, dur > 1 {
            let diff = abs(dur - fallbackDuration)
            if diff <= 3 { score += 30 }
            else if diff <= 10 { score += 15 }
            else if diff > 45 { score -= 20 }
        }
        return score
    }

    private func searchFallback(
        key: String,
        title: String,
        fullArtist: String,
        primaryArtist: String,
        queries: [String],
        index: Int,
        fallbackDuration: Double,
        completion: @escaping (LyricsFetchResult) -> Void
    ) {
        guard index < queries.count else {
            completion(LyricsFetchResult(lines: [], synced: false, duration: fallbackDuration, source: ""))
            return
        }
        var comps = URLComponents(string: "https://lrclib.net/api/search")!
        comps.queryItems = [URLQueryItem(name: "q", value: queries[index])]
        guard let url = comps.url else {
            searchFallback(key: key, title: title, fullArtist: fullArtist, primaryArtist: primaryArtist, queries: queries, index: index + 1, fallbackDuration: fallbackDuration, completion: completion)
            return
        }
        var req = URLRequest(url: url, timeoutInterval: 7)
        req.setValue("WindowBar/0.13 (macOS)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            if let self, let data, let list = try? JSONDecoder().decode([LRCLibRecord].self, from: data), !list.isEmpty {
                let ranked = list.compactMap { rec -> (LRCLibRecord, Int)? in
                    guard let s = Self.scoreRecord(rec, title: title, fullArtist: fullArtist, primaryArtist: primaryArtist, fallbackDuration: fallbackDuration) else { return nil }
                    return (rec, s)
                }.sorted { $0.1 > $1.1 }
                for (candidate, _) in ranked {
                    if let res = self.decodeAndSave(key: key, record: candidate, fallbackDuration: fallbackDuration) {
                        completion(res)
                        return
                    }
                }
            }
            self?.searchFallback(key: key, title: title, fullArtist: fullArtist, primaryArtist: primaryArtist, queries: queries, index: index + 1, fallbackDuration: fallbackDuration, completion: completion)
        }.resume()
    }

    private func fetchNetEaseFallback(
        key: String,
        title: String,
        fullArtist: String,
        primaryArtist: String,
        fallbackDuration: Double,
        completion: @escaping (LyricsFetchResult?) -> Void
    ) {
        let query = primaryArtist.isEmpty ? title : "\(title) \(primaryArtist)"
        var comps = URLComponents(string: "https://music.163.com/api/search/get")!
        comps.queryItems = [
            URLQueryItem(name: "s", value: query),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "limit", value: "6")
        ]
        guard let url = comps.url else { completion(nil); return }
        var req = URLRequest(url: url, timeoutInterval: 7)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")

        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let self, let data,
                  let resp = try? JSONDecoder().decode(NetEaseSearchResponse.self, from: data),
                  let songs = resp.result?.songs, !songs.isEmpty else {
                completion(nil)
                return
            }
            let matched = songs.compactMap { s -> (NetEaseSearchResponse.Result.Song, Int)? in
                let candTitle = s.name ?? ""
                let candArtist = s.artists?.compactMap(\.name).joined(separator: " / ") ?? ""
                guard QQMusicParser.titleMatches(target: title, candidate: candTitle),
                      QQMusicParser.artistMatches(target: fullArtist, candidate: candArtist) else {
                    return nil
                }
                var sc = 50
                if Self.cleanedTitle(candTitle).caseInsensitiveCompare(title) == .orderedSame { sc += 40 }
                if !primaryArtist.isEmpty && candArtist.localizedCaseInsensitiveContains(primaryArtist) { sc += 30 }
                return (s, sc)
            }.max(by: { $0.1 < $1.1 })?.0

            guard let best = matched else {
                completion(nil)
                return
            }

            let songDuration = (best.duration ?? 0) / 1000.0
            let bestDur = songDuration > 1 ? songDuration : fallbackDuration
            self.fetchNetEaseLyricByID(key: key, songID: best.id, fallbackDuration: bestDur, completion: completion)
        }.resume()
    }

    private func fetchNetEaseLyricByID(
        key: String,
        songID: Int,
        fallbackDuration: Double,
        completion: @escaping (LyricsFetchResult?) -> Void
    ) {
        var comps = URLComponents(string: "https://music.163.com/api/song/lyric")!
        comps.queryItems = [
            URLQueryItem(name: "id", value: "\(songID)"),
            URLQueryItem(name: "lv", value: "1"),
            URLQueryItem(name: "kv", value: "1"),
            URLQueryItem(name: "tv", value: "-1")
        ]
        guard let url = comps.url else { completion(nil); return }
        var req = URLRequest(url: url, timeoutInterval: 7)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")

        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let self, let data,
                  let resp = try? JSONDecoder().decode(NetEaseLyricResponse.self, from: data),
                  let raw = resp.lrc?.lyric, !raw.isEmpty else {
                completion(nil)
                return
            }
            let parsed = LRCParser.parse(raw)
            if !parsed.isEmpty {
                let res = LyricsFetchResult(lines: parsed, synced: true, duration: Self.inferredDuration(from: parsed, fallback: fallbackDuration), source: "网易云")
                self.save(key: key, source: "网易云", raw: raw, result: res)
                completion(res)
                return
            }
            completion(nil)
        }.resume()
    }

    private func save(key: String, source: String, raw: String, result: LyricsFetchResult) {
        memory[key] = result
        if let url = diskURL(for: key) {
            let payload = "#source:\(source)\n\(raw)"
            try? payload.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

// MARK: - Album Artwork Cache & Fetcher

private struct ITunesSearchResponse: Decodable {
    struct Track: Decodable {
        let trackName: String?
        let artistName: String?
        let artworkUrl100: String?
        let artworkUrl60: String?
    }
    let results: [Track]
}

private struct NetEaseDetailResponse: Decodable {
    struct Song: Decodable {
        struct Album: Decodable {
            let picUrl: String?
        }
        let album: Album?
    }
    let songs: [Song]?
}

private final class ArtworkCacheStore {
    static let shared = ArtworkCacheStore()
    private var memory: [String: Data] = [:]
    private let cacheDir: URL?

    private init() {
        if let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let dir = base.appendingPathComponent("WindowBar/artwork", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            cacheDir = dir
        } else {
            cacheDir = nil
        }
    }

    private func diskURL(for key: String) -> URL? {
        guard let cacheDir else { return nil }
        let safe = key.replacingOccurrences(of: "[^a-zA-Z0-9\\u4e00-\\u9fa5_-]", with: "_", options: .regularExpression)
        let trimmed = String(safe.prefix(120))
        return cacheDir.appendingPathComponent("\(trimmed).jpg")
    }

    private static func primaryArtist(_ artist: String) -> String {
        for sep in ["/", "、", "&", ",", " feat. ", " ft. "] {
            if let range = artist.range(of: sep, options: .caseInsensitive) {
                let first = String(artist[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !first.isEmpty { return first }
            }
        }
        return artist.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func fetch(title: String, artist: String, completion: @escaping (Data?) -> Void) {
        let key = "\(title.lowercased())|\(artist.lowercased())"
        if let cached = memory[key] {
            completion(cached)
            return
        }
        if let url = diskURL(for: key), let data = try? Data(contentsOf: url), !data.isEmpty, NSImage(data: data) != nil {
            memory[key] = data
            completion(data)
            return
        }

        let cleanT = QQMusicParser.cleanedTrackTitle(title)
        let cleanA = Self.primaryArtist(artist)
        let term = cleanA.isEmpty ? cleanT : "\(cleanT) \(cleanA)"
        var comps = URLComponents(string: "https://itunes.apple.com/search")!
        comps.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "5")
        ]
        guard let url = comps.url else {
            fetchNetEaseArtwork(key: key, title: cleanT, artist: cleanA, completion: completion)
            return
        }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("WindowBar/0.13 (macOS)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let self else { return }
            if let data, let resp = try? JSONDecoder().decode(ITunesSearchResponse.self, from: data), !resp.results.isEmpty {
                let targetT = cleanT.lowercased()
                let targetA = cleanA.lowercased()
                let best = resp.results.max { a, b in
                    func score(_ t: ITunesSearchResponse.Track) -> Int {
                        var sc = 0
                        let st = QQMusicParser.cleanedTrackTitle(t.trackName ?? "").lowercased()
                        if st == targetT { sc += 40 }
                        else if st.contains(targetT) || targetT.contains(st) { sc += 20 }
                        let sa = (t.artistName ?? "").lowercased()
                        if !targetA.isEmpty && (sa == targetA || sa.contains(targetA) || targetA.contains(sa)) { sc += 30 }
                        if t.artworkUrl100 != nil { sc += 5 }
                        return sc
                    }
                    return score(a) < score(b)
                }
                if let rawURL = best?.artworkUrl100 ?? best?.artworkUrl60 {
                    let hiRes = rawURL
                        .replacingOccurrences(of: "100x100bb", with: "300x300bb")
                        .replacingOccurrences(of: "60x60bb", with: "300x300bb")
                    self.downloadImage(urlString: hiRes, key: key) { imgData in
                        if let imgData {
                            completion(imgData)
                        } else {
                            self.fetchNetEaseArtwork(key: key, title: cleanT, artist: cleanA, completion: completion)
                        }
                    }
                    return
                }
            }
            self.fetchNetEaseArtwork(key: key, title: cleanT, artist: cleanA, completion: completion)
        }.resume()
    }

    private func fetchNetEaseArtwork(key: String, title: String, artist: String, completion: @escaping (Data?) -> Void) {
        let query = artist.isEmpty ? title : "\(title) \(artist)"
        var comps = URLComponents(string: "https://music.163.com/api/search/get")!
        comps.queryItems = [
            URLQueryItem(name: "s", value: query),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "limit", value: "3")
        ]
        guard let url = comps.url else { completion(nil); return }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        req.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")

        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let self, let data,
                  let resp = try? JSONDecoder().decode(NetEaseSearchResponse.self, from: data),
                  let first = resp.result?.songs?.first else {
                completion(nil)
                return
            }
            var dComps = URLComponents(string: "https://music.163.com/api/song/detail")!
            dComps.queryItems = [URLQueryItem(name: "ids", value: "[\(first.id)]")]
            guard let dURL = dComps.url else { completion(nil); return }
            var dReq = URLRequest(url: dURL, timeoutInterval: 8)
            dReq.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
            dReq.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")

            URLSession.shared.dataTask(with: dReq) { [weak self] dData, _, _ in
                guard let self, let dData,
                      let detail = try? JSONDecoder().decode(NetEaseDetailResponse.self, from: dData),
                      let picUrl = detail.songs?.first?.album?.picUrl, !picUrl.isEmpty else {
                    completion(nil)
                    return
                }
                let sized = picUrl.contains("?") ? picUrl : "\(picUrl)?param=300y300"
                self.downloadImage(urlString: sized, key: key, completion: completion)
            }.resume()
        }.resume()
    }

    private func downloadImage(urlString: String, key: String, completion: @escaping (Data?) -> Void) {
        guard let url = URL(string: urlString) else { completion(nil); return }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("WindowBar/0.13 (macOS)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let self, let data, !data.isEmpty, NSImage(data: data) != nil else {
                completion(nil)
                return
            }
            self.memory[key] = data
            if let disk = self.diskURL(for: key) {
                try? data.write(to: disk, options: .atomic)
            }
            completion(data)
        }.resume()
    }
}

// MARK: - Now Playing State

struct NowPlayingState: Equatable {
    var isActive: Bool = false
    var isPlaying: Bool = false
    var title: String = ""
    var artist: String = ""
    var album: String = ""
    var appName: String = ""
    var bundleIdentifier: String? = nil
    var duration: Double = 0
    var position: Double = 0
    var artworkData: Data? = nil

    var displayTitle: String {
        if !title.isEmpty { return title }
        if !appName.isEmpty { return appName }
        return "未在播放"
    }

    var compactBarLabel: String {
        guard isActive else { return "" }
        if !title.isEmpty { return title }
        return appName
    }

    var tooltip: String {
        guard isActive else { return "正在播放 · 点击打开媒体控制" }
        var parts: [String] = []
        if !title.isEmpty { parts.append(title) }
        if !artist.isEmpty { parts.append(artist) }
        if !appName.isEmpty { parts.append("[\(appName)]") }
        return parts.joined(separator: " — ")
    }
}

// MARK: - Native Now Playing Engine

final class NowPlayingEngine: ObservableObject {
    static let shared = NowPlayingEngine()

    @Published private(set) var state = NowPlayingState()
    @Published private(set) var lyrics: [LyricsLine] = []
    @Published private(set) var isSyncedLyrics: Bool = false
    @Published private(set) var isLoadingLyrics: Bool = false
    @Published private(set) var lyricsSource: String = ""
    @Published private(set) var lyricOffset: Double = 0
    @Published private(set) var activeLyricIndex: Int? = nil
    @Published private(set) var currentLyricLine: String = ""
    @Published private(set) var displayPosition: Double = 0
    @Published private(set) var estimatedDuration: Double = 0
    @Published var showLyricsInBar: Bool {
        didSet {
            UserDefaults.standard.set(showLyricsInBar, forKey: "nowPlayingShowLyricsInBar")
        }
    }

    var effectiveDuration: Double {
        state.duration > 1 ? state.duration : estimatedDuration
    }

    var hasNativeProgress: Bool {
        state.duration > 1
    }

    var onStateChanged: ((NowPlayingState) -> Void)?

    private static let placeholderTitles: Set<String> = ["QQ音乐", "QQMusic", "网易云音乐", "IINA", "正在播放", "未在播放"]
    private let pollQueue = DispatchQueue(label: "windowbar.nowplaying.poll", qos: .utility)
    private let mrCallbackQueue = DispatchQueue(label: "windowbar.nowplaying.mr", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var lyricSyncTimer: Timer?
    private var positionAnchorTime: Double = 0
    private var positionAnchorDate: Date = Date()
    private var currentTrackKey: String = ""
    private var fetchedArtworkData: Data? = nil
    private(set) var artworkImage: NSImage? = nil
    private var isSleeping = false
    private var started = false

    private typealias MRGetInfoFn = @convention(c) (DispatchQueue, @escaping ([String: Any]) -> Void) -> Void
    private typealias MRGetPlayingFn = @convention(c) (DispatchQueue, @escaping (Bool) -> Void) -> Void
    private typealias MRGetPIDFn = @convention(c) (DispatchQueue, @escaping (pid_t) -> Void) -> Void
    private var mrGetInfo: MRGetInfoFn?
    private var mrGetPlaying: MRGetPlayingFn?
    private var mrGetPID: MRGetPIDFn?
    private var lastQQTrack: (title: String, artist: String)?

    private init() {
        if UserDefaults.standard.object(forKey: "nowPlayingShowLyricsInBar") != nil {
            self.showLyricsInBar = UserDefaults.standard.bool(forKey: "nowPlayingShowLyricsInBar")
        } else {
            self.showLyricsInBar = true
        }
        loadMediaRemoteSymbols()
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.isSleeping = true
        }
        ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.isSleeping = false
            self?.refreshNow()
        }
    }

    func start() {
        guard !started else { return }
        started = true
        let t = DispatchSource.makeTimerSource(queue: pollQueue)
        t.schedule(deadline: .now() + 0.4, repeating: .milliseconds(1200), leeway: .milliseconds(200))
        t.setEventHandler { [weak self] in
            self?.pollTick()
        }
        t.resume()
        timer = t

        DispatchQueue.main.async { [weak self] in
            let sync = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in
                self?.updateActiveLyric()
            }
            RunLoop.main.add(sync, forMode: .common)
            self?.lyricSyncTimer = sync
        }
    }

    func refreshNow() {
        pollQueue.async { [weak self] in
            self?.pollTick()
        }
    }

    private func loadMediaRemoteSymbols() {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY) else { return }
        if let sym = dlsym(handle, "MRMediaRemoteGetNowPlayingInfo") {
            mrGetInfo = unsafeBitCast(sym, to: MRGetInfoFn.self)
        }
        if let sym = dlsym(handle, "MRMediaRemoteGetNowPlayingApplicationIsPlaying") {
            mrGetPlaying = unsafeBitCast(sym, to: MRGetPlayingFn.self)
        }
        if let sym = dlsym(handle, "MRMediaRemoteGetNowPlayingApplicationPID") {
            mrGetPID = unsafeBitCast(sym, to: MRGetPIDFn.self)
        }
    }

    private func pollTick() {
        guard !isSleeping else { return }

        let fromMR = queryMediaRemote()
        let isQQMediaRemote = (fromMR?.bundleIdentifier == "com.tencent.QQMusicMac")

        // For non-QQ players (Apple Music, Spotify, browsers, etc.), MediaRemote is authoritative when playing.
        // QQ Music macOS frequently leaves stale track metadata stuck in MediaRemote after skipping/pausing,
        // so always verify QQ Music against its live AX playback bar first.
        if let fromMR, !isQQMediaRemote, fromMR.isActive, fromMR.isPlaying {
            publish(fromMR)
            return
        }

        let running = NSWorkspace.shared.runningApplications
        let runningBundleIDs = Set(running.compactMap(\.bundleIdentifier))

        if runningBundleIDs.contains("com.apple.Music"), let music = queryAppleMusic() {
            if music.isPlaying || fromMR == nil || isQQMediaRemote {
                publish(music)
                return
            }
        }
        if runningBundleIDs.contains("com.spotify.client"), let spotify = querySpotify() {
            if spotify.isPlaying || fromMR == nil || isQQMediaRemote {
                publish(spotify)
                return
            }
        }
        if let qqApp = running.first(where: { $0.bundleIdentifier == "com.tencent.QQMusicMac" }) {
            let qqQuery = queryQQMusic(pid: qqApp.processIdentifier)
            let allowUnattributedMR = (fromMR != nil && fromMR?.bundleIdentifier == nil)
            let reconciled = QQMusicParser.reconcile(
                qq: qqQuery,
                mediaRemote: fromMR,
                lastTrack: lastQQTrack,
                allowUnattributedMR: allowUnattributedMR
            )
            if let track = reconciled.updatedLastTrack {
                lastQQTrack = track
            }
            if reconciled.state.isPlaying || fromMR == nil || isQQMediaRemote || allowUnattributedMR {
                publish(reconciled.state)
                return
            }
        }
        if let fromMR, fromMR.isActive {
            publish(fromMR)
            return
        }

        let knownPlayers: [(bundleID: String, name: String)] = [
            ("com.netease.163music", "网易云音乐"),
            ("com.colliderli.iina", "IINA")
        ]
        for player in knownPlayers where runningBundleIDs.contains(player.bundleID) {
            let fallback = NowPlayingState(
                isActive: true,
                isPlaying: state.bundleIdentifier == player.bundleID ? state.isPlaying : false,
                title: player.name,
                artist: "点击控制播放",
                album: "",
                appName: player.name,
                bundleIdentifier: player.bundleID,
                duration: 0,
                position: 0,
                artworkData: nil
            )
            publish(fallback)
            return
        }

        publish(NowPlayingState())
    }

    private func publish(_ next: NowPlayingState) {
        DispatchQueue.main.async {
            let prevPlaying = self.state.isPlaying
            let isRealTrack = next.isActive && !next.title.isEmpty && !Self.placeholderTitles.contains(next.title)
            let trackKey = isRealTrack ? "\(next.title)|\(next.artist)" : ""
            let trackChanged = trackKey != self.currentTrackKey

            if trackChanged {
                self.currentTrackKey = trackKey
                self.lyrics = []
                self.isSyncedLyrics = false
                self.lyricsSource = ""
                self.lyricOffset = 0
                self.activeLyricIndex = nil
                self.currentLyricLine = ""
                self.estimatedDuration = 0
                self.fetchedArtworkData = nil
                self.artworkImage = next.artworkData.flatMap(NSImage.init(data:))
                self.positionAnchorTime = next.duration > 1 ? next.position : 0
                self.positionAnchorDate = Date()
                if !trackKey.isEmpty {
                    self.loadLyrics(title: next.title, artist: next.artist, duration: next.duration, expectedKey: trackKey)
                    if next.artworkData == nil {
                        self.loadArtwork(title: next.title, artist: next.artist, expectedKey: trackKey)
                    }
                }
            } else if next.duration > 1 {
                self.positionAnchorTime = next.position
                self.positionAnchorDate = Date()
            } else {
                // Player does not expose native playback position (e.g. QQ Music):
                // maintain a synthetic local clock that freezes on pause and resumes on play.
                if prevPlaying && !next.isPlaying {
                    self.positionAnchorTime = self.interpolatedPosition()
                    self.positionAnchorDate = Date()
                } else if !prevPlaying && next.isPlaying {
                    self.positionAnchorDate = Date()
                }
            }

            var merged = next
            if merged.artworkData == nil, let cachedArt = self.fetchedArtworkData {
                merged.artworkData = cachedArt
            } else if let nativeArt = merged.artworkData, nativeArt != self.state.artworkData {
                self.artworkImage = NSImage(data: nativeArt)
            }

            if self.state != merged {
                self.state = merged
                self.onStateChanged?(merged)
            }
            self.updateActiveLyric()
        }
    }

    private func loadArtwork(title: String, artist: String, expectedKey: String) {
        ArtworkCacheStore.shared.fetch(title: title, artist: artist) { [weak self] data in
            DispatchQueue.main.async {
                guard let self, self.currentTrackKey == expectedKey, let data else { return }
                self.fetchedArtworkData = data
                self.artworkImage = NSImage(data: data)
                var updated = self.state
                if updated.artworkData != data {
                    updated.artworkData = data
                    self.state = updated
                    self.onStateChanged?(updated)
                }
            }
        }
    }

    private func loadLyrics(title: String, artist: String, duration: Double, expectedKey: String, forceRefresh: Bool = false) {
        isLoadingLyrics = true
        LyricsCacheStore.shared.fetch(title: title, artist: artist, duration: duration, forceRefresh: forceRefresh) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.currentTrackKey == expectedKey else { return }
                self.isLoadingLyrics = false
                self.lyrics = result.lines
                self.isSyncedLyrics = result.synced
                self.lyricsSource = result.source
                if self.state.duration <= 1 && result.duration > 1 {
                    self.estimatedDuration = result.duration
                }
                self.updateActiveLyric()
            }
        }
    }

    func reloadLyrics() {
        guard !currentTrackKey.isEmpty else { return }
        lyrics = []
        isSyncedLyrics = false
        lyricsSource = ""
        activeLyricIndex = nil
        currentLyricLine = ""
        loadLyrics(title: state.title, artist: state.artist, duration: state.duration, expectedKey: currentTrackKey, forceRefresh: true)
    }

    func adjustLyricOffset(by delta: Double) {
        let clamped = max(-15, min(15, lyricOffset + delta))
        lyricOffset = (clamped * 10).rounded() / 10
        updateActiveLyric()
    }

    func resetLyricOffset() {
        lyricOffset = 0
        updateActiveLyric()
    }

    private func interpolatedPosition() -> Double {
        let dur = effectiveDuration
        guard state.isPlaying else { return dur > 0 ? min(dur, positionAnchorTime) : positionAnchorTime }
        let elapsed = Date().timeIntervalSince(positionAnchorDate)
        let est = positionAnchorTime + max(0, elapsed)
        return dur > 0 ? min(dur, est) : est
    }

    private func updateActiveLyric() {
        let pos = interpolatedPosition()
        if abs(displayPosition - pos) >= 0.2 {
            displayPosition = pos
        }
        guard state.isActive, isSyncedLyrics, !lyrics.isEmpty else {
            if activeLyricIndex != nil { activeLyricIndex = nil }
            if !currentLyricLine.isEmpty { currentLyricLine = "" }
            return
        }
        let idx = LRCParser.activeIndex(in: lyrics, at: max(0, pos + lyricOffset))
        if activeLyricIndex != idx {
            activeLyricIndex = idx
        }
        let text = idx.map { lyrics[$0].text } ?? ""
        if currentLyricLine != text {
            currentLyricLine = text
        }
    }

    private func queryMediaRemote() -> NowPlayingState? {
        guard let mrGetInfo else { return nil }
        let sem = DispatchSemaphore(value: 0)
        var info: [String: Any] = [:]
        // Must NOT dispatch onto `pollQueue` while waiting on `pollQueue` (serial queue deadlock).
        mrGetInfo(mrCallbackQueue) { dict in
            info = dict
            sem.signal()
        }
        guard sem.wait(timeout: .now() + 0.35) == .success, !info.isEmpty else { return nil }

        let title = (info["kMRMediaRemoteNowPlayingInfoTitle"] as? String) ?? ""
        guard !title.isEmpty else { return nil }
        let artist = (info["kMRMediaRemoteNowPlayingInfoArtist"] as? String) ?? ""
        let album = (info["kMRMediaRemoteNowPlayingInfoAlbum"] as? String) ?? ""
        let duration = (info["kMRMediaRemoteNowPlayingInfoDuration"] as? Double) ?? 0
        let rawElapsed = (info["kMRMediaRemoteNowPlayingInfoElapsedTime"] as? Double) ?? 0
        let rate = (info["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? Double) ?? 0
        let timestamp = info["kMRMediaRemoteNowPlayingInfoTimestamp"] as? Date
        let artwork = info["kMRMediaRemoteNowPlayingInfoArtworkData"] as? Data

        var playing = rate > 0
        if let mrGetPlaying {
            let pSem = DispatchSemaphore(value: 0)
            mrGetPlaying(mrCallbackQueue) { flag in
                playing = flag
                pSem.signal()
            }
            _ = pSem.wait(timeout: .now() + 0.2)
        }

        // MediaRemote ElapsedTime is a snapshot taken at Timestamp; advance by delta when playing.
        var elapsed = rawElapsed
        if playing, let ts = timestamp {
            let delta = max(0, Date().timeIntervalSince(ts))
            let effectiveRate = rate > 0 ? rate : 1.0
            elapsed = rawElapsed + delta * effectiveRate
            if duration > 0 { elapsed = min(duration, elapsed) }
        }

        var resolvedAppName = "正在播放"
        var resolvedBundleID: String? = nil
        if let mrGetPID {
            let pidSem = DispatchSemaphore(value: 0)
            var pid: pid_t = 0
            mrGetPID(mrCallbackQueue) { p in
                pid = p
                pidSem.signal()
            }
            if pidSem.wait(timeout: .now() + 0.25) == .success, pid > 0,
               let app = NSRunningApplication(processIdentifier: pid) {
                resolvedAppName = app.localizedName ?? resolvedAppName
                resolvedBundleID = app.bundleIdentifier
            }
        }

        return NowPlayingState(
            isActive: true,
            isPlaying: playing,
            title: title,
            artist: artist,
            album: album,
            appName: resolvedAppName,
            bundleIdentifier: resolvedBundleID,
            duration: duration,
            position: elapsed,
            artworkData: artwork
        )
    }

    private func queryAppleMusic() -> NowPlayingState? {
        let script = """
        tell application "Music"
            if player state is stopped then return ""
            set st to (player state as string)
            set tName to name of current track
            set tArtist to artist of current track
            set tAlbum to album of current track
            set tDur to duration of current track
            set tPos to player position
            return st & "|||" & tName & "|||" & tArtist & "|||" & tAlbum & "|||" & tDur & "|||" & tPos
        end tell
        """
        guard let output = runAppleScript(script), !output.isEmpty else { return nil }
        let parts = output.components(separatedBy: "|||")
        guard parts.count >= 6 else { return nil }
        let isPlaying = parts[0].lowercased() == "playing"
        return NowPlayingState(
            isActive: true,
            isPlaying: isPlaying,
            title: parts[1],
            artist: parts[2],
            album: parts[3],
            appName: "音乐",
            bundleIdentifier: "com.apple.Music",
            duration: Double(parts[4]) ?? 0,
            position: Double(parts[5]) ?? 0,
            artworkData: nil
        )
    }

    private func querySpotify() -> NowPlayingState? {
        let script = """
        tell application "Spotify"
            if player state is stopped then return ""
            set st to (player state as string)
            set tName to name of current track
            set tArtist to artist of current track
            set tAlbum to album of current track
            set tDur to (duration of current track) / 1000
            set tPos to player position
            return st & "|||" & tName & "|||" & tArtist & "|||" & tAlbum & "|||" & tDur & "|||" & tPos
        end tell
        """
        guard let output = runAppleScript(script), !output.isEmpty else { return nil }
        let parts = output.components(separatedBy: "|||")
        guard parts.count >= 6 else { return nil }
        let isPlaying = parts[0].lowercased() == "playing"
        return NowPlayingState(
            isActive: true,
            isPlaying: isPlaying,
            title: parts[1],
            artist: parts[2],
            album: parts[3],
            appName: "Spotify",
            bundleIdentifier: "com.spotify.client",
            duration: Double(parts[4]) ?? 0,
            position: Double(parts[5]) ?? 0,
            artworkData: nil
        )
    }

    // MARK: - Native QQ Music Adapter (AXUIElement + Menu Bar + CoreAudio)

    private func queryQQMusic(pid: pid_t) -> QQMusicQueryResult {
        let appEl = AXUIElementCreateApplication(pid)
        var title = ""
        var artist = ""
        let isCoreAudioActive = AppVolumeController.isProcessRunningOutput(pid: pid)
        var isPlaying = isCoreAudioActive
        var hasDefinitivePlayState = false
        var position: Double = 0
        var duration: Double = 0

        // 1. Check QQ Music menu bar ("控制" -> "暂停" means currently playing, "播放" means paused)
        if let menuPlaying = Self.axDetectMenuPlayingState(appEl: appEl) {
            isPlaying = menuPlaying
            hasDefinitivePlayState = true
        }

        // 2. Inspect all QQ Music windows (main AXStandardWindow may not be at index 0)
        var winRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &winRef) == .success,
           let windows = winRef as? [AXUIElement] {
            for win in windows {
                // Fast path: QQ Music macOS playback control bar ("播放控制栏")
                if let barInfo = Self.axInspectQQMusicPlaybackBar(window: win) {
                    if let parsed = barInfo.track {
                        title = parsed.title
                        artist = parsed.artist
                    }
                    if let barPlaying = barInfo.isPlaying {
                        isPlaying = barPlaying
                        hasDefinitivePlayState = true
                    }
                    if let pair = barInfo.timePair {
                        position = pair.position
                        duration = pair.duration
                    }
                    if !title.isEmpty { break }
                }

                if title.isEmpty,
                   let winTitle = Self.axString(win, kAXTitleAttribute),
                   let parsed = QQMusicParser.parseTitleAndArtist(winTitle) {
                    title = parsed.title
                    artist = parsed.artist
                }
            }

            if title.isEmpty, let mainWin = windows.first(where: { Self.axString($0, kAXSubroleAttribute) == kAXStandardWindowSubrole as String }) ?? windows.first {
                let collected = Self.axCollectPlaybackInfo(root: mainWin, maxNodes: 260)
                if let btnPlaying = collected.isPlaying {
                    isPlaying = btnPlaying
                    hasDefinitivePlayState = true
                }
                if let pair = QQMusicParser.parseTimePair(from: collected.texts) {
                    position = pair.position
                    duration = pair.duration
                }
                for text in collected.texts {
                    if let parsed = QQMusicParser.parseTitleAndArtist(text) {
                        title = parsed.title
                        artist = parsed.artist
                        break
                    }
                }
            }
        }

        // 3. Fallback: read CGWindowList title if AX window list was empty (e.g. minimized)
        if title.isEmpty,
           let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for info in list {
                guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t, ownerPID == pid,
                      let name = info[kCGWindowName as String] as? String,
                      let parsed = QQMusicParser.parseTitleAndArtist(name) else { continue }
                title = parsed.title
                artist = parsed.artist
                break
            }
        }

        let state = NowPlayingState(
            isActive: true,
            isPlaying: isPlaying,
            title: title,
            artist: artist,
            album: "",
            appName: "QQ音乐",
            bundleIdentifier: "com.tencent.QQMusicMac",
            duration: duration,
            position: position,
            artworkData: nil
        )
        return QQMusicQueryResult(
            state: state,
            hasLiveTrack: !title.isEmpty,
            hasDefinitivePlayState: hasDefinitivePlayState,
            isCoreAudioActive: isCoreAudioActive
        )
    }

    private static func axString(_ el: AXUIElement, _ attr: String) -> String? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &val) == .success else { return nil }
        return val as? String
    }

    private static func axDetectMenuPlayingState(appEl: AXUIElement) -> Bool? {
        var barRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXMenuBarAttribute as CFString, &barRef) == .success,
              let bar = barRef else { return nil }
        let barEl = bar as! AXUIElement
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(barEl, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let topItems = childrenRef as? [AXUIElement] else { return nil }
        for item in topItems {
            let t = axString(item, kAXTitleAttribute) ?? ""
            guard t.contains("控制") || t.lowercased().contains("play") || t.lowercased().contains("control") else { continue }
            var subRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(item, kAXChildrenAttribute as CFString, &subRef) == .success,
                  let menus = subRef as? [AXUIElement], let menu = menus.first else { continue }
            var itemsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(menu, kAXChildrenAttribute as CFString, &itemsRef) == .success,
                  let entries = itemsRef as? [AXUIElement] else { continue }
            for entry in entries {
                let title = axString(entry, kAXTitleAttribute) ?? ""
                if title == "暂停" || title.lowercased() == "pause" { return true }
                if title == "播放" || title.lowercased() == "play" { return false }
            }
        }
        return nil
    }

    private static func axPressQQMusicMenuItem(pid: pid_t, titles: [String]) -> Bool {
        let appEl = AXUIElementCreateApplication(pid)
        var barRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXMenuBarAttribute as CFString, &barRef) == .success,
              let bar = barRef else { return false }
        let barEl = bar as! AXUIElement
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(barEl, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let topItems = childrenRef as? [AXUIElement] else { return false }
        for item in topItems {
            let t = axString(item, kAXTitleAttribute) ?? ""
            guard t.contains("控制") || t.lowercased().contains("play") || t.lowercased().contains("control") else { continue }
            var subRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(item, kAXChildrenAttribute as CFString, &subRef) == .success,
                  let menus = subRef as? [AXUIElement], let menu = menus.first else { continue }
            var itemsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(menu, kAXChildrenAttribute as CFString, &itemsRef) == .success,
                  let entries = itemsRef as? [AXUIElement] else { continue }
            for entry in entries {
                let entryTitle = (axString(entry, kAXTitleAttribute) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if titles.contains(where: { entryTitle.caseInsensitiveCompare($0) == .orderedSame }) {
                    return AXUIElementPerformAction(entry, kAXPressAction as CFString) == .success
                }
            }
        }
        return false
    }

    private static func axInspectQQMusicPlaybackBar(window: AXUIElement) -> (track: (title: String, artist: String)?, isPlaying: Bool?, timePair: (position: Double, duration: Double)?)? {
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else { return nil }
        for child in children {
            let desc = axString(child, kAXDescriptionAttribute) ?? ""
            guard desc == "播放控制栏" || desc.contains("播放控制") else { continue }
            var subRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(child, kAXChildrenAttribute as CFString, &subRef) == .success,
                  let controls = subRef as? [AXUIElement] else { continue }
            var track: (title: String, artist: String)? = nil
            var isPlaying: Bool? = nil
            var texts: [String] = []
            for ctrl in controls {
                let cDesc = (axString(ctrl, kAXDescriptionAttribute) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let cTitle = (axString(ctrl, kAXTitleAttribute) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let cVal = (axString(ctrl, kAXValueAttribute) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                for candidate in [cDesc, cTitle, cVal] where !candidate.isEmpty {
                    texts.append(candidate)
                    if track == nil, let parsed = QQMusicParser.parseTitleAndArtist(candidate) {
                        track = parsed
                    }
                }
                if isPlaying == nil, let parsedState = QQMusicParser.parsePlayPauseState(cDesc) {
                    isPlaying = parsedState
                }
            }
            let timePair = QQMusicParser.parseTimePair(from: texts)
            return (track, isPlaying, timePair)
        }
        return nil
    }

    private static func axCollectPlaybackInfo(root: AXUIElement, maxNodes: Int) -> (texts: [String], isPlaying: Bool?) {
        var queue: [AXUIElement] = [root]
        var visited = 0
        var texts: [String] = []
        var isPlaying: Bool? = nil

        while !queue.isEmpty && visited < maxNodes {
            let node = queue.removeFirst()
            visited += 1
            let role = axString(node, kAXRoleAttribute) ?? ""
            if role == kAXStaticTextRole as String {
                if let val = axString(node, kAXValueAttribute), !val.isEmpty {
                    texts.append(val)
                } else if let title = axString(node, kAXTitleAttribute), !title.isEmpty {
                    texts.append(title)
                }
            } else if role == kAXButtonRole as String, isPlaying == nil {
                let desc = (axString(node, kAXDescriptionAttribute) ?? "") + " " + (axString(node, kAXTitleAttribute) ?? "")
                if desc.contains("暂停") || desc.lowercased().contains("pause") {
                    isPlaying = true
                } else if desc == "播放" || desc.contains("播放 ") || desc.lowercased() == "play" {
                    isPlaying = false
                }
            }
            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children where queue.count + visited < maxNodes {
                    queue.append(child)
                }
            }
        }
        return (texts, isPlaying)
    }

    private func runAppleScript(_ source: String) -> String? {
        var error: NSDictionary?
        guard let script = NSAppleScript(source: source) else { return nil }
        let result = script.executeAndReturnError(&error)
        guard error == nil else { return nil }
        return result.stringValue
    }

    // MARK: - Playback Controls

    func togglePlayPause() {
        let bundle = state.bundleIdentifier
        pollQueue.async { [weak self] in
            if bundle == "com.apple.Music" {
                _ = self?.runAppleScript("tell application \"Music\" to playpause")
            } else if bundle == "com.spotify.client" {
                _ = self?.runAppleScript("tell application \"Spotify\" to playpause")
            } else if bundle == "com.tencent.QQMusicMac",
                      let pid = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundle })?.processIdentifier,
                      Self.axPressQQMusicMenuItem(pid: pid, titles: ["暂停", "播放", "Pause", "Play"]) {
                // Controlled directly via QQ Music native menu bar
            } else {
                Self.sendMediaKey(NX_KEYTYPE_PLAY)
                DispatchQueue.main.async {
                    if let self, self.state.isActive {
                        var updated = self.state
                        updated.isPlaying.toggle()
                        self.state = updated
                        self.onStateChanged?(updated)
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                self?.refreshNow()
            }
        }
    }

    func nextTrack() {
        let bundle = state.bundleIdentifier
        pollQueue.async { [weak self] in
            if bundle == "com.apple.Music" {
                _ = self?.runAppleScript("tell application \"Music\" to next track")
            } else if bundle == "com.spotify.client" {
                _ = self?.runAppleScript("tell application \"Spotify\" to next track")
            } else if bundle == "com.tencent.QQMusicMac",
                      let pid = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundle })?.processIdentifier,
                      Self.axPressQQMusicMenuItem(pid: pid, titles: ["下一首", "Next"]) {
                // Controlled directly via QQ Music native menu bar
            } else {
                Self.sendMediaKey(NX_KEYTYPE_NEXT)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self?.refreshNow()
            }
        }
    }

    func previousTrack() {
        let bundle = state.bundleIdentifier
        pollQueue.async { [weak self] in
            if bundle == "com.apple.Music" {
                _ = self?.runAppleScript("tell application \"Music\" to previous track")
            } else if bundle == "com.spotify.client" {
                _ = self?.runAppleScript("tell application \"Spotify\" to previous track")
            } else if bundle == "com.tencent.QQMusicMac",
                      let pid = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundle })?.processIdentifier,
                      Self.axPressQQMusicMenuItem(pid: pid, titles: ["上一首", "Previous"]) {
                // Controlled directly via QQ Music native menu bar
            } else {
                Self.sendMediaKey(NX_KEYTYPE_PREVIOUS)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self?.refreshNow()
            }
        }
    }

    func seek(to seconds: Double) {
        let bundle = state.bundleIdentifier
        let target = max(0, seconds)
        DispatchQueue.main.async {
            self.positionAnchorTime = target
            self.positionAnchorDate = Date()
            self.displayPosition = target
            self.updateActiveLyric()
        }
        pollQueue.async { [weak self] in
            if bundle == "com.apple.Music" {
                _ = self?.runAppleScript("tell application \"Music\" to set player position to \(target)")
            } else if bundle == "com.spotify.client" {
                _ = self?.runAppleScript("tell application \"Spotify\" to set player position to \(target)")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self?.refreshNow()
            }
        }
    }

    func openPlayerApp() {
        if let bundle = state.bundleIdentifier,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Music") {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    private static func sendMediaKey(_ key: Int32) {
        func post(down: Bool) {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00)
            let data1 = Int((key << 16) | (down ? 0xa00 : 0xb00))
            guard let ev = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: 8,
                data1: data1,
                data2: -1
            )?.cgEvent else { return }
            ev.post(tap: .cghidEventTap)
        }
        post(down: true)
        post(down: false)
    }
}

// MARK: - Now Playing Popover View

struct NowPlayingPopoverView: View {
    @ObservedObject var engine = NowPlayingEngine.shared
    @ObservedObject var audio = AudioController.shared
    @ObservedObject var appVolume = AppVolumeController.shared
    var onClose: () -> Void
    var onLyricsToggled: (Bool) -> Void = { _ in }

    @State private var isScrubbing = false
    @State private var scrubPosition: Double = 0
    @State private var showLyricsPanel = true
    @State private var controlAppVolume = true

    static let panelWidth: CGFloat = 324

    var body: some View {
        let st = engine.state
        VStack(spacing: 11) {
            // Top Track Header
            HStack(spacing: 12) {
                artworkView(state: st)
                    .frame(width: 54, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(Color.primary.opacity(0.10), lineWidth: 0.75)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    Text(st.displayTitle)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    if !st.artist.isEmpty {
                        Text(st.album.isEmpty ? st.artist : "\(st.artist) · \(st.album)")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    } else {
                        Text(st.isActive ? st.appName : "打开音乐播放器即可同步控制")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    if !st.appName.isEmpty {
                        Button {
                            onClose()
                            engine.openPlayerApp()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.up.forward.app")
                                    .font(.system(size: 9.5))
                                Text(st.appName)
                                    .font(.system(size: 10, weight: .medium))
                            }
                            .foregroundColor(PanelPalette.ink)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 1)
                    }
                }
                Spacer(minLength: 4)

                // Lyrics drawer toggle button
                Button {
                    showLyricsPanel.toggle()
                    onLyricsToggled(showLyricsPanel)
                } label: {
                    Text("词")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(showLyricsPanel ? PanelPalette.inkContrast : .secondary)
                        .frame(width: 26, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(showLyricsPanel ? PanelPalette.ink : Color.primary.opacity(0.08))
                        )
                }
                .buttonStyle(.plain)
                .help("展开/收起同步歌词")
            }

            // Expandable Synced Lyrics View
            if showLyricsPanel {
                VStack(spacing: 6) {
                    HStack(spacing: 4) {
                        let sourceTag = engine.lyricsSource.isEmpty ? "" : " · \(engine.lyricsSource)"
                        Text(engine.isSyncedLyrics ? "同步歌词\(sourceTag)" : "歌词\(sourceTag)")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        if engine.isSyncedLyrics {
                            HStack(spacing: 2) {
                                Button {
                                    engine.adjustLyricOffset(by: -0.5)
                                } label: {
                                    Text("-0.5s")
                                        .font(.system(size: 9, weight: .medium, design: .rounded))
                                        .foregroundColor(.secondary)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1.5)
                                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.06)))
                                }
                                .buttonStyle(.plain)
                                .help("歌词延后 0.5 秒")

                                if abs(engine.lyricOffset) >= 0.05 {
                                    Button {
                                        engine.resetLyricOffset()
                                    } label: {
                                        Text(String(format: "%+.1fs", engine.lyricOffset))
                                            .font(.system(size: 9, weight: .semibold, design: .rounded))
                                            .foregroundColor(PanelPalette.ink)
                                            .padding(.horizontal, 3)
                                    }
                                    .buttonStyle(.plain)
                                    .help("点击归零偏移")
                                }

                                Button {
                                    engine.adjustLyricOffset(by: 0.5)
                                } label: {
                                    Text("+0.5s")
                                        .font(.system(size: 9, weight: .medium, design: .rounded))
                                        .foregroundColor(.secondary)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1.5)
                                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.06)))
                                }
                                .buttonStyle(.plain)
                                .help("歌词提前 0.5 秒")
                            }
                        }
                        Button {
                            engine.reloadLyrics()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(.secondary)
                                .frame(width: 18, height: 18)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))
                        }
                        .buttonStyle(.plain)
                        .help("重新匹配歌词")
                        PanelPillButton(
                            title: engine.showLyricsInBar ? "栏词：开" : "栏词：关",
                            isActive: engine.showLyricsInBar,
                            tint: nil,
                            fontSize: 9.5,
                            horizontalPadding: 6,
                            verticalPadding: 2
                        ) {
                            engine.showLyricsInBar.toggle()
                        }
                    }

                    if engine.isLoadingLyrics {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text("正在匹配歌词…")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 132)
                    } else if engine.lyrics.isEmpty {
                        VStack(spacing: 4) {
                            Image(systemName: "text.quote")
                                .font(.system(size: 16))
                                .foregroundColor(.secondary.opacity(0.6))
                            Text(st.isActive && !st.title.isEmpty ? "未找到匹配歌词" : "播放音乐后自动匹配同步歌词")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 132)
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView(.vertical, showsIndicators: false) {
                                LazyVStack(alignment: .leading, spacing: 7) {
                                    ForEach(engine.lyrics) { line in
                                        let isCurrent = engine.activeLyricIndex == line.id
                                        Button {
                                            if engine.isSyncedLyrics {
                                                engine.seek(to: line.time)
                                            }
                                        } label: {
                                            Text(line.text)
                                                .font(.system(size: isCurrent ? 12.5 : 11, weight: isCurrent ? .semibold : .regular))
                                                .foregroundColor(isCurrent ? .primary : .secondary.opacity(0.75))
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .padding(.vertical, 2)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .id(line.id)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 8)
                            }
                            .frame(height: 152)
                            .panelCardSurface(cornerRadius: 9)
                            .onAppear {
                                if let idx = engine.activeLyricIndex {
                                    proxy.scrollTo(idx, anchor: .center)
                                }
                            }
                            .onChange(of: engine.activeLyricIndex) { _, newIdx in
                                if let idx = newIdx {
                                    withAnimation(.easeInOut(duration: 0.25)) {
                                        proxy.scrollTo(idx, anchor: .center)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // Progress Bar
            let totalDuration = engine.effectiveDuration
            let currentPos = engine.displayPosition
            if totalDuration > 1 {
                VStack(spacing: 4) {
                    PanelCapsuleSlider(
                        value: Binding(
                            get: { isScrubbing ? scrubPosition : min(currentPos, totalDuration) },
                            set: { val in
                                isScrubbing = true
                                scrubPosition = val
                            }
                        ),
                        range: 0...totalDuration,
                        variant: .slim,
                        onEditingChanged: { editing in
                            if !editing {
                                isScrubbing = false
                                engine.seek(to: scrubPosition)
                            }
                        }
                    )

                    HStack {
                        Text(formatTime(isScrubbing ? scrubPosition : currentPos))
                        Spacer()
                        Text("-\(formatTime(max(0, totalDuration - (isScrubbing ? scrubPosition : currentPos))))")
                    }
                    .font(.system(size: 9.5, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                }
            }

            // Transport Controls
            HStack(spacing: 26) {
                Button {
                    engine.previousTrack()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.primary)
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.panelHover(cornerRadius: 18, washInset: 0))

                Button {
                    engine.togglePlayPause()
                } label: {
                    ZStack {
                        Circle()
                            .fill(PanelPalette.ink)
                            .frame(width: 42, height: 42)
                        Image(systemName: st.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(PanelPalette.inkContrast)
                            .offset(x: st.isPlaying ? 0 : 1)
                    }
                }
                .buttonStyle(.plain)

                Button {
                    engine.nextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.primary)
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.panelHover(cornerRadius: 18, washInset: 0))
            }

            PanelSectionDivider()

            // Inline Per-Media / System Volume
            let matchedSession = appVolume.session(forBundleID: st.bundleIdentifier)
            let useAppVol = controlAppVolume && matchedSession != nil
            VStack(spacing: 5) {
                if matchedSession != nil {
                    HStack {
                        Text(useAppVol ? "\(st.appName) 独立音量" : "系统主音量")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundColor(.secondary)
                        Spacer()
                        PanelPillButton(
                            title: useAppVol ? "切至系统音量" : "切至应用音量",
                            isActive: useAppVol,
                            tint: nil,
                            fontSize: 9,
                            horizontalPadding: 6,
                            verticalPadding: 1.5
                        ) {
                            controlAppVolume.toggle()
                        }
                    }
                }

                if useAppVol, let session = matchedSession {
                    HStack(spacing: 8) {
                        Button {
                            appVolume.toggleMute(for: session)
                        } label: {
                            Image(systemName: session.isMuted || session.volume <= 0.005 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 11.5))
                                .foregroundColor(session.isMuted ? PanelPalette.softRed : PanelPalette.ink)
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(.panelHover(cornerRadius: 5, washInset: 1))

                        PanelCapsuleSlider(
                            value: Binding(
                                get: { session.isMuted ? 0 : Double(session.volume) * 100 },
                                set: { appVolume.setVolume(Float($0 / 100.0), for: session) }
                            ),
                            range: 0...100,
                            variant: .slim,
                            tint: nil
                        )

                        Text(session.isMuted ? "静音" : "\(Int((session.volume * 100).rounded()))%")
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                            .frame(minWidth: 30, alignment: .trailing)
                    }
                } else {
                    HStack(spacing: 8) {
                        Button {
                            audio.toggleMute()
                        } label: {
                            Image(systemName: audio.volumeSymbol)
                                .font(.system(size: 11.5))
                                .foregroundColor(audio.isMuted ? PanelPalette.softRed : .secondary)
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(.panelHover(cornerRadius: 5, washInset: 1))

                        if audio.canControlVolume {
                            PanelCapsuleSlider(
                                value: Binding(
                                    get: { Double(audio.volume) * 100 },
                                    set: { audio.setVolume(Float($0 / 100.0)) }
                                ),
                                range: 0...100,
                                variant: .slim
                            )
                        } else {
                            Text(audio.defaultOutputName)
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                            Spacer()
                        }

                        Text(audio.isMuted ? "静音" : "\(Int((audio.volume * 100).rounded()))%")
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                            .frame(minWidth: 30, alignment: .trailing)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: Self.panelWidth)
    }

    @ViewBuilder
    private func artworkView(state: NowPlayingState) -> some View {
        if let data = state.artworkData, let img = NSImage(data: data) {
            Image(nsImage: img)
                .resizable()
                .scaledToFill()
        } else if let bundle = state.bundleIdentifier,
                  let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            Image(nsImage: icon)
                .resizable()
                .scaledToFit()
                .padding(6)
                .background(Color.primary.opacity(0.06))
        } else {
            ZStack {
                LinearGradient(
                    colors: [Color.primary.opacity(0.14), Color.primary.opacity(0.05)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Image(systemName: state.isPlaying ? "waveform" : "music.note")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(PanelPalette.ink)
            }
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

// MARK: - Bottom Taskbar Now Playing Controller

final class NowPlayingTrayController: NSObject {
    private let panel: GlassPopoverPanel
    private let hostingVC: NSHostingController<NowPlayingPopoverView>
    private var showingLyrics = true
    private var lastKnownHasProgress = false

    var onWillOpen: (() -> Void)?
    var isShown: Bool { panel.isShown }

    override init() {
        hostingVC = NSHostingController(rootView: NowPlayingPopoverView(onClose: {}))
        panel = GlassPopoverPanel(contentViewController: hostingVC)
        super.init()
        hostingVC.rootView = NowPlayingPopoverView(
            onClose: { [weak self] in self?.closePopover() },
            onLyricsToggled: { [weak self] expanded in
                guard let self else { return }
                self.showingLyrics = expanded
                self.panel.updateSize(self.currentPanelSize(), animated: true)
            }
        )
        NowPlayingEngine.shared.onStateChanged = { [weak self] _ in
            self?.syncPanelSizeIfNeeded()
        }
        NowPlayingEngine.shared.start()
    }

    private func syncPanelSizeIfNeeded() {
        guard panel.isShown else { return }
        let hasProgress = NowPlayingEngine.shared.effectiveDuration > 1
        if hasProgress != lastKnownHasProgress {
            lastKnownHasProgress = hasProgress
            panel.updateSize(currentPanelSize(), animated: true)
        }
    }

    private func currentPanelSize() -> NSSize {
        let hasAppVol = AppVolumeController.shared.session(forBundleID: NowPlayingEngine.shared.state.bundleIdentifier) != nil
        let baseHeight: CGFloat = (NowPlayingEngine.shared.effectiveDuration > 1 ? 236 : 204) + (hasAppVol ? 22 : 0)
        let extra: CGFloat = showingLyrics ? 190 : 0
        return NSSize(width: NowPlayingPopoverView.panelWidth, height: baseHeight + extra)
    }

    func toggle(above taskbar: TaskbarPanel, anchor: NSView) {
        if panel.isShown {
            let same = panel.currentHost === taskbar
            closePopover()
            if same { return }
        }
        onWillOpen?()
        NowPlayingEngine.shared.refreshNow()
        AudioController.shared.refresh()
        AppVolumeController.shared.refresh()
        lastKnownHasProgress = NowPlayingEngine.shared.effectiveDuration > 1
        panel.show(above: taskbar, anchor: anchor, size: currentPanelSize())
    }

    func closePopover() {
        panel.closePanel()
    }
}


// MARK: - QQ Music Text & Time Parser

enum QQMusicParser {
    private static let ignoredTitles: Set<String> = [
        "QQ音乐", "QQMusic", "音乐馆", "推荐", "播客", "雷达", "我喜欢", "本地和下载", "最近播放", "试听列表"
    ]

    /// Interprets QQ Music playback bar play/pause button AXDescription:
    /// - `"暂停"` / `"暂停播放"` / `"Pause"` => currently playing (`true`)
    /// - `"播放"` / `"开始播放"` / `"Play"` => currently paused (`false`)
    static func parsePlayPauseState(_ raw: String) -> Bool? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let lower = s.lowercased()
        if s == "暂停" || s == "暂停播放" || lower == "pause" {
            return true
        }
        if s == "播放" || s == "开始播放" || lower == "play" {
            return false
        }
        return nil
    }

    /// Strips parenthetical/bracketed suffixes (e.g. OST/movie/show tags, Live, Explicit)
    /// that QQ Music appends to track titles so lyrics search matches cleanly.
    static func cleanedTrackTitle(_ title: String) -> String {
        let stripped = title.replacingOccurrences(
            of: #"\s*[\(\[（【][^\)\]）】]*[\)\]）】]"#,
            with: "",
            options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? title.trimmingCharacters(in: .whitespacesAndNewlines) : stripped
    }

    private static func normalizedMatchKey(_ text: String) -> String {
        text.lowercased().replacingOccurrences(
            of: #"[^a-z0-9\u4e00-\u9fa5]"#,
            with: "",
            options: .regularExpression
        )
    }

    static func titleMatches(target: String, candidate: String) -> Bool {
        let t = normalizedMatchKey(cleanedTrackTitle(target))
        let c = normalizedMatchKey(cleanedTrackTitle(candidate))
        guard !t.isEmpty, !c.isEmpty else { return false }
        return t == c || c.contains(t) || t.contains(c)
    }

    /// Strict artist verification so title-only search results from unrelated artists are rejected.
    static func artistMatches(target: String, candidate: String) -> Bool {
        let targetTokens = target
            .components(separatedBy: CharacterSet(charactersIn: "/、&,"))
            .map { normalizedMatchKey($0) }
            .filter { !$0.isEmpty }
        guard !targetTokens.isEmpty else { return true }
        let candTokens = candidate
            .components(separatedBy: CharacterSet(charactersIn: "/、&,"))
            .map { normalizedMatchKey($0) }
            .filter { !$0.isEmpty }
        guard !candTokens.isEmpty else { return false }
        for t in targetTokens {
            for c in candTokens {
                if t == c || (min(t.count, c.count) >= 2 && (c.contains(t) || t.contains(c))) {
                    return true
                }
            }
        }
        return false
    }

    /// Parses typical QQ Music window/bar strings such as:
    /// - `"歌曲名：Devil in Disguise - 歌手名：Marino"`
    /// - `"晴天 - 周杰伦"` or `"七里香 - 周杰伦 - QQ音乐"`
    static func parseTitleAndArtist(_ raw: String) -> (title: String, artist: String)? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !ignoredTitles.contains(cleaned) else { return nil }

        // QQ Music macOS playback control bar AXDescription format: "歌曲名：X - 歌手名：Y"
        if cleaned.contains("歌曲名：") || cleaned.contains("歌曲名:") {
            let normalized = cleaned
                .replacingOccurrences(of: "歌曲名：", with: "")
                .replacingOccurrences(of: "歌曲名:", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            for artistTag in [" - 歌手名：", " - 歌手名:", " — 歌手名：", " 歌手名：", " 歌手名:"] {
                if let range = normalized.range(of: artistTag) {
                    let t = String(normalized[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let a = String(normalized[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty && !ignoredTitles.contains(t) {
                        return (t, a)
                    }
                }
            }
            if !normalized.isEmpty && !ignoredTitles.contains(normalized) {
                return (normalized, "")
            }
        }

        for suffix in [" - QQ音乐", " — QQ音乐", " - QQMusic"] where cleaned.hasSuffix(suffix) {
            cleaned = String(cleaned.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !cleaned.isEmpty, !ignoredTitles.contains(cleaned) else { return nil }
        for sep in [" - ", " — ", " – "] {
            if let range = cleaned.range(of: sep) {
                let t = String(cleaned[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let a = String(cleaned[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty && !a.isEmpty && !ignoredTitles.contains(t) {
                    return (t, a)
                }
            }
        }
        return nil
    }

    /// Extracts `(position, duration)` in seconds from AX text labels like `"01:23 / 04:29"` or separate `"01:23"` & `"04:29"`.
    static func parseTimePair(from texts: [String]) -> (position: Double, duration: Double)? {
        let pairPattern = #"^(\d{1,2}):(\d{2})\s*/\s*(\d{1,2}):(\d{2})$"#
        if let regex = try? NSRegularExpression(pattern: pairPattern) {
            for t in texts {
                let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
                let ns = s as NSString
                if let m = regex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) {
                    let p = (Double(ns.substring(with: m.range(at: 1))) ?? 0) * 60 + (Double(ns.substring(with: m.range(at: 2))) ?? 0)
                    let d = (Double(ns.substring(with: m.range(at: 3))) ?? 0) * 60 + (Double(ns.substring(with: m.range(at: 4))) ?? 0)
                    if d > 1 && p <= d { return (p, d) }
                }
            }
        }

        let singlePattern = #"^(\d{1,2}):(\d{2})$"#
        guard let singleRegex = try? NSRegularExpression(pattern: singlePattern) else { return nil }
        var times: [Double] = []
        for t in texts {
            let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
            let ns = s as NSString
            if let m = singleRegex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) {
                let secs = (Double(ns.substring(with: m.range(at: 1))) ?? 0) * 60 + (Double(ns.substring(with: m.range(at: 2))) ?? 0)
                times.append(secs)
            }
        }
        if times.count >= 2 {
            let pos = times[0]
            let dur = times[1]
            if dur > 1 && pos <= dur { return (pos, dur) }
        }
        return nil
    }

    /// Reconciles live QQ Music AX query results with MediaRemote and cached track fallback.
    static func reconcile(
        qq: QQMusicQueryResult,
        mediaRemote: NowPlayingState?,
        lastTrack: (title: String, artist: String)?,
        allowUnattributedMR: Bool = false
    ) -> (state: NowPlayingState, updatedLastTrack: (title: String, artist: String)?) {
        let validQQMR: NowPlayingState? = {
            guard let mr = mediaRemote,
                  !mr.title.isEmpty,
                  mr.title != "QQ音乐" else { return nil }
            if mr.bundleIdentifier == "com.tencent.QQMusicMac" { return mr }
            if allowUnattributedMR && mr.bundleIdentifier == nil { return mr }
            return nil
        }()

        // 1. Live AX/CGWindow track is authoritative (protects against stale QQ Music MediaRemote cache).
        if qq.hasLiveTrack {
            var merged = qq.state
            if let mr = validQQMR, titleMatches(target: merged.title, candidate: mr.title) {
                if merged.artworkData == nil { merged.artworkData = mr.artworkData }
                if merged.duration <= 1, mr.duration > 1 {
                    merged.duration = mr.duration
                    merged.position = mr.position
                }
            }
            return (merged, (merged.title, merged.artist))
        }

        // 2. AX has no visible window (closed to background/minimized/other Space): fall back to valid QQ MediaRemote.
        // Do NOT let a potentially stale background AXMenuBar overwrite MediaRemote's isPlaying=true to false.
        if let mr = validQQMR {
            var merged = mr
            merged.appName = "QQ音乐"
            merged.bundleIdentifier = "com.tencent.QQMusicMac"
            merged.isPlaying = mr.isPlaying || qq.isCoreAudioActive
            return (merged, (merged.title, merged.artist))
        }

        // 3. Neither live AX nor valid QQ MediaRemote is available: use last known track or placeholder.
        var merged = qq.state
        if qq.isCoreAudioActive {
            merged.isPlaying = true
        }
        if let prev = lastTrack, !prev.title.isEmpty {
            merged.title = prev.title
            merged.artist = prev.artist
        } else {
            merged.title = "QQ音乐"
        }
        return (merged, lastTrack)
    }
}

struct QQMusicQueryResult {
    var state: NowPlayingState
    var hasLiveTrack: Bool
    var hasDefinitivePlayState: Bool
    var isCoreAudioActive: Bool = false
}
