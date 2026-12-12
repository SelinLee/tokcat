using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

// Windows 10/11 include winsqlite3. Open the client's database read-only.
public static class TokcatWorkCatalog {
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_open_v2(byte[] filename, out IntPtr db, int flags, IntPtr vfs);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_close(IntPtr db);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_busy_timeout(IntPtr db, int ms);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_prepare_v2(IntPtr db, byte[] sql, int size, out IntPtr stmt, IntPtr tail);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_step(IntPtr stmt);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_finalize(IntPtr stmt);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern IntPtr sqlite3_column_text(IntPtr stmt, int column);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_column_bytes(IntPtr stmt, int column);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_column_type(IntPtr stmt, int column);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern double sqlite3_column_double(IntPtr stmt, int column);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_column_int(IntPtr stmt, int column);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern long sqlite3_column_int64(IntPtr stmt, int column);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_bind_int64(IntPtr stmt, int index, long value);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_bind_text(IntPtr stmt, int index, byte[] text, int size, IntPtr destructor);
    [DllImport("winsqlite3.dll", CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_reset(IntPtr stmt);
    static byte[] Utf8(string s) { return Encoding.UTF8.GetBytes(s + "\0"); }
    static string Text(IntPtr stmt, int column) {
        IntPtr p = sqlite3_column_text(stmt, column); if (p == IntPtr.Zero) return null;
        int n = sqlite3_column_bytes(stmt, column); byte[] bytes = new byte[n]; Marshal.Copy(p, bytes, 0, n); return Encoding.UTF8.GetString(bytes);
    }
    static IntPtr Prepare(IntPtr db, string sql) {
        IntPtr stmt; if (sqlite3_prepare_v2(db, Utf8(sql), -1, out stmt, IntPtr.Zero) != 0) throw new InvalidOperationException("Work catalog query failed"); return stmt;
    }
    // Never reuse an old route or receipt if a client database is locked, replaced
    // or incompatible. Each poll owns and releases its read-only snapshot.
    static T ReadCodexQuery<T>(string home, string file, string sql, Func<IntPtr,T> read) where T : class {
        if (String.IsNullOrWhiteSpace(home)) return null;
        IntPtr db = IntPtr.Zero, stmt = IntPtr.Zero;
        try {
            string path = Path.Combine(home, file);
            if (!File.Exists(path) || sqlite3_open_v2(Utf8(path), out db, 1 | 0x8000, IntPtr.Zero) != 0) return null;
            if (sqlite3_prepare_v2(db, Utf8(sql), -1, out stmt, IntPtr.Zero) != 0) return null;
            return read(stmt);
        } catch (ArgumentException) { return null; }
        catch (DllNotFoundException) { return null; }
        catch (EntryPointNotFoundException) { return null; }
        finally {
            if (stmt != IntPtr.Zero) sqlite3_finalize(stmt);
            if (db != IntPtr.Zero) sqlite3_close(db);
        }
    }
    static readonly UTF8Encoding StrictUtf8 = new UTF8Encoding(false, true);
    static string CodexText(IntPtr stmt, int column) {
        if (sqlite3_column_type(stmt, column) != 3) return null;
        IntPtr ptr = sqlite3_column_text(stmt, column);
        int size = sqlite3_column_bytes(stmt, column);
        if (ptr == IntPtr.Zero || size < 1 || size > 4096) return null;
        byte[] bytes = new byte[size];
        Marshal.Copy(ptr, bytes, 0, size);
        return Array.IndexOf(bytes, (byte)0) < 0 ? StrictUtf8.GetString(bytes) : null;
    }
    public static string ReadCodexRoute(string home) {
        const string query = "SELECT value FROM settings WHERE key = 'desktop-last-route-v1' COLLATE BINARY LIMIT 2";
        return ReadCodexQuery<string>(home, ".codex-global-state.sqlite", query, stmt => {
            if (sqlite3_step(stmt) != 100) return null;
            string json = CodexText(stmt, 0);
            // The key is profile-scoped. More than one row makes the route ambiguous.
            return sqlite3_step(stmt) == 101 ? json : null;
        });
    }
    public static Dictionary<string,string> ReadCodexReceipts(string home, string[] threadIds) {
        var empty = new Dictionary<string,string>(StringComparer.Ordinal);
        if (threadIds == null || threadIds.Length == 0) return empty;
        const string query = "SELECT first_unread_turn IS NULL, last_published_turn, revision " +
                             "FROM thread_read_receipts WHERE thread_id = ?1 COLLATE BINARY LIMIT 2";
        return ReadCodexQuery<Dictionary<string,string>>(home, "state_5.sqlite", query, stmt => {
            var matches = new Dictionary<string,string>(StringComparer.Ordinal);
            foreach (string id in threadIds) {
                Guid guid;
                if (id == null || id.Length != 36 || !Guid.TryParseExact(id, "D", out guid)) continue;
                // SQLITE_TRANSIENT copies the managed buffer before the call returns.
                if (sqlite3_reset(stmt) != 0 || sqlite3_bind_text(stmt, 1, Utf8(id), -1, new IntPtr(-1)) != 0) return null;
                int result = sqlite3_step(stmt);
                if (result == 101) continue;
                if (result != 100) return null;
                bool read = sqlite3_column_int(stmt, 0) == 1;
                string turn = CodexText(stmt, 1), revision = CodexText(stmt, 2);
                if (sqlite3_step(stmt) != 101) return null;
                if (read && !String.IsNullOrWhiteSpace(turn) && !String.IsNullOrWhiteSpace(revision)) matches[id] = turn;
            }
            return matches;
        }) ?? empty;
    }
    public sealed class Row { public string Host, Id, Title; public double Updated; public int? Status; }
    public sealed class BuddyRow { public string Id, Project, Title, Status, Model; public double Updated; }
    public sealed class ProxyRow { public string App, Provider, Model, Input, Output, CacheRead, CacheWrite, ReportedCost; public long CreatedAt; }
    public static ProxyRow[] ReadProxy(string path, long from, long until) {
        IntPtr db; int result = sqlite3_open_v2(Utf8(path), out db, 1 | 0x8000, IntPtr.Zero);
        if (result != 0) { if (db != IntPtr.Zero) sqlite3_close(db); throw new InvalidOperationException("CC Switch database unavailable"); }
        try {
            sqlite3_busy_timeout(db, 500);
            const string query = "SELECT app_type,provider_id,COALESCE(NULLIF(pricing_model,''),NULLIF(model,''),request_model),input_tokens,output_tokens,cache_read_tokens,cache_creation_tokens,total_cost_usd,created_at FROM proxy_request_logs WHERE data_source='proxy' AND created_at>=?1 AND created_at<?2 ORDER BY created_at DESC LIMIT 100001";
            var rows = new List<ProxyRow>(); IntPtr stmt = Prepare(db, query);
            try {
                if (sqlite3_bind_int64(stmt, 1, from) != 0 || sqlite3_bind_int64(stmt, 2, until) != 0) throw new InvalidOperationException("CC Switch query binding failed");
                int rc; while ((rc = sqlite3_step(stmt)) == 100) rows.Add(new ProxyRow {
                    App=Text(stmt,0), Provider=Text(stmt,1), Model=Text(stmt,2), Input=Text(stmt,3), Output=Text(stmt,4),
                    CacheRead=Text(stmt,5), CacheWrite=Text(stmt,6), ReportedCost=Text(stmt,7), CreatedAt=sqlite3_column_int64(stmt,8)
                });
                if (rc != 101) throw new InvalidOperationException("CC Switch database read failed");
            } finally { sqlite3_finalize(stmt); }
            return rows.ToArray();
        } finally { sqlite3_close(db); }
    }
    public static BuddyRow[] ReadBuddy(string path, double since) {
        IntPtr db; int result = sqlite3_open_v2(Utf8(path), out db, 1 | 0x8000, IntPtr.Zero);
        if (result != 0) { if (db != IntPtr.Zero) sqlite3_close(db); throw new InvalidOperationException("WorkBuddy database unavailable"); }
        try {
            sqlite3_busy_timeout(db, 100);
            const string query = "SELECT id,cwd,COALESCE(NULLIF(TRIM(custom_title),''),title,''),status,MAX(updated_at,COALESCE(last_activity_at,0)),model FROM sessions WHERE deleted_at IS NULL AND LOWER(status) != 'archived' ORDER BY 5 DESC LIMIT 500";
            var rows = new List<BuddyRow>(); IntPtr stmt = Prepare(db, query);
            try {
                int rc; while ((rc = sqlite3_step(stmt)) == 100) {
                    string id = Text(stmt,0); Guid guid; double timestamp = sqlite3_column_double(stmt,4) / 1000.0;
                    if (!Guid.TryParse(id, out guid) || double.IsNaN(timestamp) || timestamp <= since || timestamp > DateTimeOffset.UtcNow.ToUnixTimeSeconds() + 300) continue;
                    rows.Add(new BuddyRow { Id=id, Project=Text(stmt,1), Title=Text(stmt,2), Status=Text(stmt,3), Updated=timestamp, Model=Text(stmt,5) });
                }
                if (rc != 101) throw new InvalidOperationException("WorkBuddy database read failed");
            } finally { sqlite3_finalize(stmt); }
            return rows.ToArray();
        } finally { sqlite3_close(db); }
    }
    public static Row[] Read(string path, double since) {
        IntPtr db; int result = sqlite3_open_v2(Utf8(path), out db, 1 | 0x8000, IntPtr.Zero);
        if (result != 0) { if (db != IntPtr.Zero) sqlite3_close(db); throw new InvalidOperationException("Work catalog unavailable"); }
        try {
            sqlite3_busy_timeout(db, 100);
            var columns = new HashSet<string>(); IntPtr schema = Prepare(db, "PRAGMA table_info(local_thread_catalog)");
            try { int rc; while ((rc = sqlite3_step(schema)) == 100) columns.Add(Text(schema, 1)); if (rc != 101) throw new InvalidOperationException("Work catalog schema unavailable"); } finally { sqlite3_finalize(schema); }
            foreach (string name in new[] { "host_id", "thread_id", "display_title", "source_kind", "source_updated_at", "conversation_origin" }) if (!columns.Contains(name)) throw new InvalidOperationException("Work catalog schema unsupported");
            string status = columns.Contains("chatgpt_async_status") ? "chatgpt_async_status" : "NULL";
            string recency = columns.Contains("source_recency_at") ? "COALESCE(source_recency_at,0)" : "0";
            string present = columns.Contains("missing_candidate") ? " AND missing_candidate = 0" : "";
            string query = "SELECT host_id,thread_id,display_title,MAX(source_updated_at," + recency + ")," + status + " FROM local_thread_catalog WHERE source_kind='chatgpt' AND conversation_origin IN ('tpp','flora')" + present + " ORDER BY 4 DESC LIMIT 500";
            var rows = new List<Row>(); IntPtr stmt = Prepare(db, query);
            try {
                int rc; while ((rc = sqlite3_step(stmt)) == 100) {
                    string host = Text(stmt,0), id = Text(stmt,1); double timestamp = sqlite3_column_double(stmt,3); Guid guid;
                    if (host == null || !host.StartsWith("chatgpt:", StringComparison.Ordinal) || !Guid.TryParse(id, out guid) || timestamp <= since || timestamp > DateTimeOffset.UtcNow.ToUnixTimeSeconds() + 300) continue;
                    rows.Add(new Row { Host=host, Id=id, Title=Text(stmt,2), Updated=timestamp, Status=sqlite3_column_type(stmt,4) == 5 ? (int?)null : sqlite3_column_int(stmt,4) });
                }
                if (rc != 101) throw new InvalidOperationException("Work catalog read failed");
            } finally { sqlite3_finalize(stmt); }
            return rows.ToArray();
        } finally { sqlite3_close(db); }
    }
}
