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

// MARK: - 2. 日志管理器
class WSLogger {
    static let shared = WSLogger()
    private var logFileURL: URL?
    
    private init() {
        if let documentDirectory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            let fileName = "WSLog_\(Date().timeIntervalSince1970).txt"
            logFileURL = documentDirectory.appendingPathComponent(fileName)
            print("日志文件路径: \(logFileURL?.path ?? "")")
        }
    }
    
    func writeLog(_ message: String) {
        guard let fileURL = logFileURL else { return }
        let logString = "[\(Date().description)] \(message)\n"
        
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

// MARK: - 3. 单个会话连接管理器 (负责收发、重连)
class WSConnection: ObservableObject, Identifiable {
    let id: UUID
    let urlString: String
    let displayTitle: String
    
    @Published var isConnected = false
    @Published var messages: [WSMessage] = []
    
    private var webSocketTask: URLSessionWebSocketTask?
    private var session: URLSession
    private var isIntentionalDisconnect = false
    private let retryInterval: TimeInterval = 3.0
    
    init(sessionModel: WSSession) {
        self.id = sessionModel.id
        self.urlString = sessionModel.url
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
    }
    
    func disconnect() {
        isIntentionalDisconnect = true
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
                    self?.isConnected = false
                    if self?.isIntentionalDisconnect == false {
                        self?.addSystemMessage("连接意外断开: \(error.localizedDescription)")
                        self?.addSystemMessage("将在 \(Int(self?.retryInterval ?? 3)) 秒后自动重连...")
                        DispatchQueue.main.asyncAfter(deadline: .now() + (self?.retryInterval ?? 3.0)) {
                            if self?.isConnected == false && self?.isIntentionalDisconnect == false {
                                self?.connect()
                            }
                        }
                    }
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
    
    private func addSystemMessage(_ text: String) {
        appendMessage(WSMessage(content: text, timestamp: Date(), isOutgoing: false, isSystemMessage: true))
    }
    
    private func appendMessage(_ message: WSMessage) {
        messages.append(message)
        let logPrefix = message.isSystemMessage ? "[SYSTEM]" : (message.isOutgoing ? "[SEND]" : "[RECV]")
        WSLogger.shared.writeLog("\(logPrefix) \(message.content)")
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
