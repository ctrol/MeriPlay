// meri_torrent.cpp — libtorrent 2.x C ABI 门面实现（M2-3）
// 编译：无 OpenSSL/GnuTLS（libtorrent 内置 SHA-1/SHA-256/RC4）。
#include "meri_torrent.h"

#include <libtorrent/session.hpp>
#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/torrent_handle.hpp>
#include <libtorrent/torrent_status.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/file_storage.hpp>
#include <libtorrent/alert.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/announce_entry.hpp>
#include <libtorrent/session_status.hpp>
#include <libtorrent/read_resume_data.hpp>
#include <libtorrent/magnet_uri.hpp>
#include <libtorrent/download_priority.hpp>
#include <libtorrent/units.hpp>
#include <libtorrent/error_code.hpp>
#include <libtorrent/hex.hpp>

#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <map>
#include <mutex>
#include <string>
#include <thread>
#include <vector>
#include <filesystem>

namespace fs = std::filesystem;
using namespace lt;

namespace {

constexpr int kAlertPollMs = 200;

std::string safe_copy(const char* src, size_t cap) {
    if (!src) return "";
    return std::string(src, strnlen(src, cap));
}

void copy_cstr(char* dst, size_t cap, const std::string& src) {
    if (!dst || cap == 0) return;
    std::strncpy(dst, src.c_str(), cap - 1);
    dst[cap - 1] = '\0';
}

void set_err(char* err, int err_len, const std::string& msg) {
    copy_cstr(err, static_cast<size_t>(err_len), msg);
}

struct task_state {
    torrent_handle handle;
    std::string info_hash_hex;
};

struct alert_entry { std::string info_hash; std::string name; };

} // namespace

struct mt_session {
    std::unique_ptr<lt::session> session;
    std::string save_path;
    mutable std::mutex mutex;
    std::map<int32_t, task_state> tasks;
    int32_t next_index = 0;
    std::atomic<bool> stopped{false};
    std::thread alert_thread;

    explicit mt_session(const std::string& path) : save_path(path) {}

    void start_alert_loop() {
        alert_thread = std::thread([this] {
            while (!stopped.load()) {
                std::vector<alert*> alerts;
                {
                    std::lock_guard<std::mutex> lock(mutex);
                    if (session) session->pop_alerts(&alerts);
                }
                for (auto* a : alerts) {
                    // 元数据就绪 → 立即记 info_hash 快照（供 poll_files）
                    if (auto* mra = alert_cast<metadata_received_alert>(a)) {
                        std::lock_guard<std::mutex> lock(mutex);
                        for (auto& [idx, state] : tasks) {
                            if (state.handle.is_valid() && state.handle == mra->handle) {
                                state.info_hash_hex = lt::to_hex(state.handle.info_hashes().v1.to_string());
                            }
                        }
                    }
                }
                std::this_thread::sleep_for(std::chrono::milliseconds(kAlertPollMs));
            }
        });
    }

    // 定位任务；不存在返回 nullptr（调用方持有锁）
    task_state* find_locked(int32_t idx) {
        auto it = tasks.find(idx);
        return it == tasks.end() ? nullptr : &it->second;
    }
};

extern "C" {

mt_session* mt_session_create(const char* save_path, char* err, int err_len) {
    try {
        std::error_code ec;
        fs::create_directories(safe_copy(save_path, 4096), ec);
        auto* s = new mt_session(safe_copy(save_path, 4096));
        session_params params;
        // 最小面收窄：监听 0.0.0.0:6881；显式开启 DHT/LSD 并配置多组 DHT 引导节点。
        // 默认仅 dht.libtorrent.org:25401 单个海外节点，在部分网络下无法建立路由表，
        // 导致磁力任务长期停留在元数据阶段（0 连接 / 0 KB/s）。
        // 注意：DHT 引导节点是 BT 协议基础设施，非公开磁力站或 Tracker。
        params.settings.set_bool(settings_pack::enable_dht, true);
        params.settings.set_bool(settings_pack::enable_lsd, true);
        params.settings.set_str(settings_pack::dht_bootstrap_nodes,
            "dht.libtorrent.org:25401,router.bittorrent.com:6881,"
            "dht.transmissionbt.com:6881,router.utorrent.com:6881,"
            "dht.libtorrent.org:6881");
        params.settings.set_int(settings_pack::alert_mask,
            alert_category::error | alert_category::storage |
            alert_category::status | alert_category::dht);
        params.settings.set_int(settings_pack::active_downloads, 3);
        params.settings.set_int(settings_pack::active_seeds, 3);
        params.settings.set_int(settings_pack::active_limit, 6);
        params.settings.set_bool(settings_pack::enable_upnp, false);
        params.settings.set_bool(settings_pack::enable_natpmp, false);
        s->session = std::make_unique<lt::session>(params);
        s->start_alert_loop();
        return s;
    } catch (const std::exception& e) {
        set_err(err, err_len, std::string("session 创建失败：") + e.what());
        return nullptr;
    }
}

int32_t mt_session_dht_nodes(mt_session* s) {
    if (!s || !s->session) return 0;
#ifdef __clang__
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#endif
    return static_cast<int32_t>(s->session->status().dht_nodes);
#ifdef __clang__
#pragma clang diagnostic pop
#endif
}

void mt_session_destroy(mt_session* s) {
    if (!s) return;
    s->stopped.store(true);
    if (s->alert_thread.joinable()) s->alert_thread.join();
    if (s->session) {
        // abort：不等待 tracker 通知，快速释放
        s->session->abort();
        s->session.reset();
    }
    delete s;
}

int32_t mt_add_magnet(mt_session* s, const char* magnet_uri, char* err, int err_len) {
    if (!s || !magnet_uri) { set_err(err, err_len, "参数为空"); return -1; }
    try {
        add_torrent_params atp = parse_magnet_uri(std::string(magnet_uri));
        atp.save_path = s->save_path;
        std::lock_guard<std::mutex> lock(s->mutex);
        int32_t idx = s->next_index++;
        torrent_handle h = s->session->add_torrent(atp);
        task_state st;
        st.handle = h;
        if (h.is_valid()) st.info_hash_hex = lt::to_hex(h.info_hashes().v1.to_string());
        s->tasks[idx] = st;
        return idx;
    } catch (const std::exception& e) {
        set_err(err, err_len, std::string("磁力添加失败：") + e.what());
        return -1;
    }
}

int32_t mt_add_torrent_file(mt_session* s, const char* torrent_path, char* err, int err_len) {
    if (!s || !torrent_path) { set_err(err, err_len, "参数为空"); return -1; }
    try {
        std::ifstream in(torrent_path, std::ios::binary);
        std::string buf((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
        error_code tec;
        auto atp = read_resume_data(buf, tec);
        if (tec) { set_err(err, err_len, ".torrent 解析失败：" + tec.message()); return -1; }
        atp.save_path = s->save_path;
        std::lock_guard<std::mutex> lock(s->mutex);
        int32_t idx = s->next_index++;
        torrent_handle h = s->session->add_torrent(atp);
        task_state st;
        st.handle = h;
        if (h.is_valid()) st.info_hash_hex = lt::to_hex(h.info_hashes().v1.to_string());
        s->tasks[idx] = st;
        return idx;
    } catch (const std::exception& e) {
        set_err(err, err_len, std::string("种子添加失败：") + e.what());
        return -1;
    }
}

const char* state_name(torrent_status::state_t st) {
    switch (st) {
    case torrent_status::checking_files: return "checking";
    case torrent_status::downloading_metadata: return "downloading_metadata";
    case torrent_status::downloading: return "downloading";
    case torrent_status::finished: return "finished";
    case torrent_status::seeding: return "seeding";
    case torrent_status::allocating: return "allocating";
    case torrent_status::checking_resume_data: return "checking";
    default: return "unknown";
    }
    return "unknown";
}

int mt_poll_status(mt_session* s, mt_task_status* out, int max_tasks) {
    if (!s || !out || max_tasks <= 0) return 0;
    std::lock_guard<std::mutex> lock(s->mutex);
    int count = 0;
    for (auto& [idx, state] : s->tasks) {
        if (count >= max_tasks) break;
        mt_task_status& dst = out[count];
        std::memset(&dst, 0, sizeof(dst));
        dst.task_index = idx;
        copy_cstr(dst.info_hash, sizeof(dst.info_hash), state.info_hash_hex);
        if (state.handle.is_valid()) {
            torrent_status ts = state.handle.status();
            copy_cstr(dst.name, sizeof(dst.name),
                      ts.name.empty() ? state.info_hash_hex : ts.name);
            copy_cstr(dst.state, sizeof(dst.state), state_name(ts.state));
            dst.progress = static_cast<double>(ts.progress);
            dst.total_wanted = ts.total_wanted;
            dst.total_wanted_done = ts.total_wanted_done;
            dst.download_rate = ts.download_payload_rate;
            dst.upload_rate = ts.upload_payload_rate;
            dst.num_peers = ts.num_peers;
            dst.num_seeds = ts.num_seeds;
            dst.has_metadata = ts.has_metadata ? 1 : 0;
            dst.is_paused = ts.paused ? 1 : 0;
            if (ts.errc) copy_cstr(dst.error, sizeof(dst.error), ts.errc.message());
        } else {
            copy_cstr(dst.state, sizeof(dst.state), "error");
            copy_cstr(dst.error, sizeof(dst.error), "任务句柄失效");
        }
        count++;
    }
    return count;
}

int mt_poll_files(mt_session* s, int32_t task_index, mt_file_entry* out, int max_files) {
    if (!s || max_files < 0) return 0;
    std::lock_guard<std::mutex> lock(s->mutex);
    task_state* st = s->find_locked(task_index);
    if (!st || !st->handle.is_valid()) return -1;
    auto ti = st->handle.torrent_file();
    if (!ti) return 0; // 元数据未就绪
    const file_storage& fs = ti->files();
    const int total = fs.num_files();
    if (out == nullptr) return total;   // count-only 查询
    int count = 0;
    for (int i = 0; i < total && count < max_files; i++) {
        mt_file_entry& dst = out[count];
        std::memset(&dst, 0, sizeof(dst));
        dst.file_index = i;
        copy_cstr(dst.path, sizeof(dst.path), fs.file_path(file_index_t(i)));
        dst.size = fs.file_size(file_index_t(i));
        dst.priority = static_cast<int>(st->handle.file_priority(file_index_t(i)));
        count++;
    }
    return total;
}

void mt_set_file_priority(mt_session* s, int32_t task_index, int32_t file_index, int priority) {
    if (!s) return;
    std::lock_guard<std::mutex> lock(s->mutex);
    task_state* st = s->find_locked(task_index);
    if (!st || !st->handle.is_valid()) return;
    priority = std::min(7, std::max(0, priority));
    st->handle.file_priority(file_index_t(file_index),
                                 download_priority_t(static_cast<std::uint8_t>(priority)));
}

void mt_prioritize_head_tail(mt_session* s, int32_t task_index, int32_t file_index,
                             int64_t head_bytes, int64_t tail_bytes) {
    if (!s) return;
    std::lock_guard<std::mutex> lock(s->mutex);
    task_state* st = s->find_locked(task_index);
    if (!st || !st->handle.is_valid()) return;
    auto ti = st->handle.torrent_file();
    if (!ti) return;
    const file_storage& fs = ti->files();
    if (file_index < 0 || file_index >= fs.num_files()) return;

    auto deadline_all = [&](std::int64_t start, std::int64_t end) {
        if (end <= start) return;
        peer_request first = fs.map_file(file_index_t(file_index), start, 1);
        peer_request last = fs.map_file(file_index_t(file_index),
                                        std::min<std::int64_t>(end - 1, fs.file_size(file_index_t(file_index)) - 1), 1);
        for (piece_index_t p = first.piece; p <= last.piece; ++p) {
            st->handle.set_piece_deadline(p, 0, torrent_handle::alert_when_available);
        }
    };
    const std::int64_t size = fs.file_size(file_index_t(file_index));
    deadline_all(0, std::min(head_bytes, size));
    if (tail_bytes > 0 && size > head_bytes) {
        deadline_all(size - std::min(tail_bytes, size - head_bytes), size);
    }
}

int64_t mt_ready_run(mt_session* s, int32_t task_index, int32_t file_index,
                     int64_t offset, int64_t want) {
    if (!s || want <= 0) return 0;
    std::lock_guard<std::mutex> lock(s->mutex);
    task_state* st = s->find_locked(task_index);
    if (!st || !st->handle.is_valid()) return 0;
    auto ti = st->handle.torrent_file();
    if (!ti) return 0;
    const file_storage& fs = ti->files();
    if (file_index < 0 || file_index >= fs.num_files()) return 0;
    const std::int64_t size = fs.file_size(file_index_t(file_index));
    if (offset >= size) return 0;

    torrent_status ts = st->handle.status();
    if (ts.pieces.empty()) return 0;

    peer_request begin = fs.map_file(file_index_t(file_index), offset, 1);
    piece_index_t piece = begin.piece;
    int64_t ready = 0;
    const int64_t piece_size = ti->piece_length();
    // 首个 piece：只计 [offset, piece_end) 内的部分
    if (piece >= piece_index_t(0) && piece < piece_index_t(ts.pieces.size()) && ts.pieces[piece]) {
        const int64_t piece_end = (static_cast<int64_t>(piece) + 1) * piece_size;
        // file 的绝对偏移
        const int64_t file_abs_offset = fs.file_offset(file_index_t(file_index));
        const int64_t abs_pos = file_abs_offset + offset;
        ready = std::min<int64_t>(want, piece_end - abs_pos);
        if (ready < want) {
            // 检查后续 pieces 是否完整
            int64_t remaining = want - ready;
            piece_index_t next = piece + piece_index_t(1);
            while (remaining > 0 && next < piece_index_t(ts.pieces.size()) && ts.pieces[next]) {
                const int64_t take = std::min<int64_t>(remaining, piece_size);
                ready += take;
                remaining -= take;
                ++next;
            }
        }
    }
    return std::min<int64_t>(ready, size - offset);
}

int64_t mt_read_file(mt_session* s, int32_t task_index, int32_t file_index,
                     int64_t offset, uint8_t* buf, int64_t len) {
    if (!s || !buf || len <= 0) return -1;
    std::string path;
    {
        std::lock_guard<std::mutex> lock(s->mutex);
        task_state* st = s->find_locked(task_index);
        if (!st || !st->handle.is_valid()) return -1;
        auto ti = st->handle.torrent_file();
        if (!ti) return -1;
        const file_storage& fs = ti->files();
        if (file_index < 0 || file_index >= fs.num_files()) return -1;
        path = s->save_path + "/" + fs.file_path(file_index_t(file_index));
    }
    std::ifstream in(path, std::ios::binary);
    if (!in.good()) return -1;
    in.seekg(offset, std::ios::beg);
    if (!in.good()) return -1;
    in.read(reinterpret_cast<char*>(buf), static_cast<std::streamsize>(len));
    return static_cast<int64_t>(in.gcount());
}

int32_t mt_add_tracker(mt_session* s, int32_t task_index, const char* tracker_url,
                       char* err, int err_len) {
    if (!s || !tracker_url) { set_err(err, err_len, "参数为空"); return -1; }
    const std::string url = safe_copy(tracker_url, 2048);
    if (url.empty() || (url.rfind("http://", 0) != 0 && url.rfind("https://", 0) != 0
                        && url.rfind("udp://", 0) != 0 && url.rfind("wss://", 0) != 0)) {
        set_err(err, err_len, "Tracker 地址需以 http/https/udp/wss 开头");
        return -1;
    }
    try {
        std::lock_guard<std::mutex> lock(s->mutex);
        task_state* st = s->find_locked(task_index);
        if (!st || !st->handle.is_valid()) {
            set_err(err, err_len, "任务不存在");
            return -1;
        }
        st->handle.add_tracker(announce_entry(url));
        st->handle.force_reannounce(0);
        return 0;
    } catch (const std::exception& e) {
        set_err(err, err_len, std::string("追加 Tracker 失败：") + e.what());
        return -1;
    }
}

void mt_pause(mt_session* s, int32_t task_index) {
    if (!s) return;
    std::lock_guard<std::mutex> lock(s->mutex);
    task_state* st = s->find_locked(task_index);
    if (st && st->handle.is_valid()) st->handle.pause(torrent_handle::graceful_pause);
}

void mt_resume(mt_session* s, int32_t task_index) {
    if (!s) return;
    std::lock_guard<std::mutex> lock(s->mutex);
    task_state* st = s->find_locked(task_index);
    if (st && st->handle.is_valid()) st->handle.resume();
}

void mt_remove(mt_session* s, int32_t task_index, int delete_files) {
    if (!s) return;
    std::lock_guard<std::mutex> lock(s->mutex);
    task_state* st = s->find_locked(task_index);
    if (!st) return;
    if (st->handle.is_valid()) {
        s->session->remove_torrent(st->handle, delete_files
            ? lt::session_handle::delete_files : lt::remove_flags_t{});
    }
    s->tasks.erase(task_index);
}

} // extern "C"
