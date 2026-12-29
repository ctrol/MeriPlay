// MeriPlay BT 桥接（M2-3）：libtorrent 2.x 的稳定 C ABI 门面。
// Swift 侧通过 import CLibtorrent 使用；所有调用线程安全。
// 设计要点：
//  - 内部 alert 轮询线程维护任务快照（mt_task_status），Swift 侧低频拉取
//  - 边下边播：mt_ready_run 返回 [offset, offset+want) 内连续就绪前缀，
//    LocalStreamServer 据此分块流式发送（头尾预载由 mt_prioritize_head_tail 保证 moov 先就绪）
#ifndef MERI_TORRENT_H
#define MERI_TORRENT_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct mt_session mt_session;

/// 任务状态快照（对应 MeriCore TorrentTask）
typedef struct {
    int32_t task_index;
    char info_hash[64];        // v1 hex 小写（v2 场景取 v1 或截断提示）
    char name[512];
    char state[32];            // queued/checking/downloading_metadata/downloading/finished/seeding/allocating/paused/error
    double progress;           // 0.0 - 1.0
    int64_t total_wanted;      // 选中文件总大小
    int64_t total_wanted_done; // 已下载
    int64_t download_rate;     // bytes/s（payload）
    int64_t upload_rate;       // bytes/s（payload）
    int32_t num_peers;
    int32_t num_seeds;
    int has_metadata;          // 1 = 元数据已就绪（可取文件列表）
    int is_paused;
    char error[256];           // errc message（无错为空）
} mt_task_status;

/// 文件条目（元数据就绪后有效）
typedef struct {
    int32_t file_index;
    char path[512];            // save_path 内相对路径
    int64_t size;
    int priority;              // 0=不下载 4=默认 7=最高
} mt_file_entry;

// MARK: - 会话生命周期

/// 创建 session。save_path 为下载根目录（不存在会创建）。
/// 返回 NULL 表示失败（err 填充原因）。
mt_session* mt_session_create(const char* save_path, char* err, int err_len);

void mt_session_destroy(mt_session* s);

/// DHT 路由表节点数（0 表示 DHT 未连通，可用于诊断元数据获取慢）。
int32_t mt_session_dht_nodes(mt_session* s);

// MARK: - 任务

/// 添加磁力任务，返回 task_index；<0 失败（err 填充）。
int32_t mt_add_magnet(mt_session* s, const char* magnet_uri, char* err, int err_len);

/// 添加本地 .torrent 文件任务，返回 task_index；<0 失败。
int32_t mt_add_torrent_file(mt_session* s, const char* torrent_path, char* err, int err_len);

/// 快照轮询：最多 max_tasks 条，返回实际条数。
int mt_poll_status(mt_session* s, mt_task_status* out, int max_tasks);

/// 文件列表（元数据就绪后），按 task_index 查询；返回文件数（可 > max_files，表示截断）。
int mt_poll_files(mt_session* s, int32_t task_index, mt_file_entry* out, int max_files);

// MARK: - 文件与流式读取

/// 设置单文件优先级（0=跳过 4=默认 7=最高）。
void mt_set_file_priority(mt_session* s, int32_t task_index, int32_t file_index, int priority);

/// 头尾预载（moov atom 策略）：把 [0, head_bytes) 与 [size-tail_bytes, size)
/// 覆盖的 piece 用 set_piece_deadline(0) 置为最高优先级。
void mt_prioritize_head_tail(mt_session* s, int32_t task_index, int32_t file_index,
                             int64_t head_bytes, int64_t tail_bytes);

/// 从 offset 起返回 [offset, offset+want) 区间内**连续已就绪**的字节数
/// （基于 piece bitfield；0 表示下一段 piece 未完成）。
int64_t mt_ready_run(mt_session* s, int32_t task_index, int32_t file_index,
                     int64_t offset, int64_t want);

/// 从磁盘读取已下载数据（save_path 下目标文件）。
/// 返回实际读取字节数；<0 失败。仅读取已完成区间（配合 mt_ready_run 使用）。
int64_t mt_read_file(mt_session* s, int32_t task_index, int32_t file_index,
                     int64_t offset, uint8_t* buf, int64_t len);

// MARK: - 任务控制

/// 为任务追加用户提供的 Tracker（不内置任何公开 Tracker）。
/// 返回 0 成功，<0 失败（err 填充原因）。
int32_t mt_add_tracker(mt_session* s, int32_t task_index, const char* tracker_url,
                       char* err, int err_len);

void mt_pause(mt_session* s, int32_t task_index);
void mt_resume(mt_session* s, int32_t task_index);
/// remove 任务；delete_files=1 时同时删除已下载数据。
void mt_remove(mt_session* s, int32_t task_index, int delete_files);

#ifdef __cplusplus
}
#endif
#endif /* MERI_TORRENT_H */
