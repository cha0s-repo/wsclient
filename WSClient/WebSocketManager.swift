import Foundation
import Combine
import SwiftUI

// MARK: - 1. 数据模型
struct WSMessage: Identifiable, Codable {
    let id = UUID()
    let content: String
    let timestamp: Date
    let isOutgoing: Bool
    let isSystemMessage: Bool
    
    var timeString: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter.string(from: timestamp)
    }
}

struct WSSession: Identifiable, Codable, Equatable, Hashable {
    var id = UUID()
    var name: String
    var url: String
    var lastUsed: Date
}

// MARK: - 2. 日志管理器 (按会话名与日期动态分卷)
class WSLogger {
    static let shared = WSLogger()
    
    private init() {} // 移除初始化时的固定路径
    
    // 动态计算日志文件路径
    private func getLogFileURL(sessionName: String) -> URL? {
        guard let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        
        // 1. 过滤掉会话名称中不能作为文件名的特殊字符
        let safeSessionName = sessionName
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: " ", with: "_")
        
        // 2. 获取当前日期的 YYYY-MM-DD 格式 (使用 Calendar 比 DateFormatter 更高效且绝对线程安全)
        let components = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let dateString = String(format: "%04d-%02d-%02d", components.year ?? 2024, components.month ?? 1, components.day ?? 1)
        
        // 3. 组合文件名，例如："本地测试_2024-05-20.txt"
        let fileName = "\(safeSessionName)_\(dateString).txt"
        return documentsPath.appendingPathComponent(fileName)
    }
    
    func writeLog(_ message: String, sessionName: String) {
        guard let fileURL = getLogFileURL(sessionName: sessionName) else { return }
        
        let logString = "[\(Date().description)] \(message)\n"
        
        // 如果文件存在则追加，不存在则新建
        if let handle = try? FileHandle(forWritingTo: fileURL) {
            handle.seekToEndOfFile()
            if let data = logString.data(using: .utf8) {
                handle.write(data)
            }
            try? handle.close()
        } else {
            try? logString.write(to: fileURL, atomically: true, encoding: .utf8)
        }
    }
}


// MARK: - 3. 单个会话连接管理器 (负责收发、重连、心跳保活)
class WSConnection: ObservableObject, Identifiable {
    let id: UUID
    let urlString: String
    let displayTitle: String
    let sessionName: String
    
    @Published var isConnected = false
    @Published var messages: [WSMessage] = []
    
    private var webSocketTask: URLSessionWebSocketTask?
    private var session: URLSession
    private var isIntentionalDisconnect = false
    
    // 重连与心跳配置
    private let retryInterval: TimeInterval = 3.0
    private let pingInterval: TimeInterval = 30.0 // 每 30 秒发送一次心跳
    private var pingTimer: Timer? // 心跳定时器
    
    init(sessionModel: WSSession) {
        self.id = sessionModel.id
        self.urlString = sessionModel.url
        self.sessionName = sessionModel.name
        self.session = URLSession(configuration: .default)
        
        if let url = URL(string: sessionModel.url), let host = url.host {
            self.displayTitle = host
        } else {
            self.displayTitle = "WebSocket"
        }
    }
    
    func connect() {
        guard let url = URL(string: urlString) else {
            addSystemMessage("无效的 URL 格式。请确保以 ws:// 或 wss:// 开头")
            return
        }
        
        isIntentionalDisconnect = false
        if webSocketTask != nil { disconnect() }
        
        webSocketTask = session.webSocketTask(with: url)
        webSocketTask?.resume()
        
        isConnected = true
        addSystemMessage("正在连接到 \(urlString)...")
        receiveMessage()
        
        // 连接建立后，启动心跳定时器
        startPingTimer()
    }
    
    func disconnect() {
        isIntentionalDisconnect = true
        stopPingTimer() // 断开时必须停止定时器
        
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        isConnected = false
        addSystemMessage("已断开连接")
    }
    
    func sendMessage(_ text: String) {
        guard isConnected else { return }
        let message = URLSessionWebSocketTask.Message.string(text)
        webSocketTask?.send(message) { [weak self] error in
            DispatchQueue.main.async {
                if let error = error {
                    self?.addSystemMessage("发送失败: \(error.localizedDescription)")
                } else {
                    self?.appendMessage(WSMessage(content: text, timestamp: Date(), isOutgoing: true, isSystemMessage: false))
                }
            }
        }
    }
    
    private func receiveMessage() {
        guard let currentTask = webSocketTask else { return }
        currentTask.receive { [weak self] result in
            DispatchQueue.main.async {
                guard self?.webSocketTask == currentTask else { return }
                
                switch result {
                case .failure(let error):
                    self?.handleDisconnection(error: error)
                    
                case .success(let message):
                    switch message {
                    case .string(let text):
                        self?.appendMessage(WSMessage(content: text, timestamp: Date(), isOutgoing: false, isSystemMessage: false))
                    case .data(let data):
                        self?.appendMessage(WSMessage(content: "收到二进制数据 (\(data.count) bytes)", timestamp: Date(), isOutgoing: false, isSystemMessage: true))
                    @unknown default: break
                    }
                    self?.receiveMessage()
                }
            }
        }
    }
    
    // 处理意外断开
    private func handleDisconnection(error: Error) {
        isConnected = false
        stopPingTimer() // 发生错误断开时，停掉心跳
        
        if isIntentionalDisconnect == false {
            addSystemMessage("连接意外断开: \(error.localizedDescription)")
            addSystemMessage("将在 \(Int(retryInterval)) 秒后自动重连...")
            DispatchQueue.main.asyncAfter(deadline: .now() + retryInterval) { [weak self] in
                if self?.isConnected == false && self?.isIntentionalDisconnect == false {
                    self?.connect()
                }
            }
        }
    }
    
    // MARK: - 心跳保活逻辑
    
    private func startPingTimer() {
        stopPingTimer() // 启动前确保没有旧的定时器
        
        // 在主线程创建一个定时器
        pingTimer = Timer.scheduledTimer(withTimeInterval: pingInterval, repeats: true) { [weak self] _ in
            self?.sendPing()
        }
    }
    
    private func stopPingTimer() {
        pingTimer?.invalidate()
        pingTimer = nil
    }
    
    private func sendPing() {
        webSocketTask?.sendPing { error in
            if let error = error {
                // 如果 Ping 发送失败，说明连接底层已经断了，让 receiveMessage 里的错误回调去处理重连即可
                print("心跳 Ping 发送失败: \(error.localizedDescription)")
            } else {
                // Ping 发送成功，且收到了服务端的 Pong 回复
                // 通常心跳是静默的，不需要显示在 UI 上，避免刷屏。如果调试需要，可以解除下面这行的注释
                // self.addSystemMessage("静默心跳: Ping 发送成功并收到 Pong")
            }
        }
    }
    
    private func addSystemMessage(_ text: String) {
        appendMessage(WSMessage(content: text, timestamp: Date(), isOutgoing: false, isSystemMessage: true))
    }
    
    private func appendMessage(_ message: WSMessage) {
        messages.append(message)
        let logPrefix = message.isSystemMessage ? "[SYSTEM]" : (message.isOutgoing ? "[SEND]" : "[RECV]")
        
        // 【修改】调用日志库时，把当前的 sessionName 传进去
        WSLogger.shared.writeLog("\(logPrefix) \(message.content)", sessionName: self.sessionName)
    }

    func clearHistory() {
        messages.removeAll()
        addSystemMessage("历史记录已清空")
    }
}

// MARK: - 4. 全局会话管理器 (侧边栏及后台连接池管理)
class SessionManager: ObservableObject {
    @Published var sessions: [WSSession] = []
    @Published var selectedSession: WSSession?
    
    private var activeConnections: [UUID: WSConnection] = [:]
    private let sessionsKey = "SavedWSSessions"
    
    init() { loadSessions() }
    
    func getConnection(for session: WSSession) -> WSConnection {
        if let conn = activeConnections[session.id] { return conn }
        let newConn = WSConnection(sessionModel: session)
        activeConnections[session.id] = newConn
        return newConn
    }
    
    func addNewSession(name: String, url: String) {
        let newSession = WSSession(name: name, url: url, lastUsed: Date())
        sessions.insert(newSession, at: 0)
        persistSessions()
        selectedSession = newSession
    }
    
    func deleteSession(at offsets: IndexSet) {
        for index in offsets {
            let session = sessions[index]
            activeConnections[session.id]?.disconnect()
            activeConnections.removeValue(forKey: session.id)
        }
        sessions.remove(atOffsets: offsets)
        persistSessions()
    }
    
    private func loadSessions() {
        if let data = UserDefaults.standard.data(forKey: sessionsKey),
           let decoded = try? JSONDecoder().decode([WSSession].self, from: data) {
            self.sessions = decoded
        }
    }
    
    private func persistSessions() {
        if let encoded = try? JSONEncoder().encode(sessions) {
            UserDefaults.standard.set(encoded, forKey: sessionsKey)
        }
    }
}
