//
//  MainContainerView 2.swift
//  WSClient
//
//  Created by kyle on 2026/5/5.
//


import SwiftUI

// MARK: - 1. 主容器 (侧边栏 + 路由)
struct MainContainerView: View {
    @StateObject private var sessionManager = SessionManager()
    @State private var showingAddSheet = false
    @State private var newSessionName = ""
    @State private var newSessionUrl = "ws://"
    
    var body: some View {
        NavigationSplitView {
            List(selection: $sessionManager.selectedSession) {
                ForEach(sessionManager.sessions) { session in
                    NavigationLink(value: session) {
                        VStack(alignment: .leading) {
                            Text(session.name).font(.headline)
                            Text(session.url).font(.caption).foregroundColor(.gray).lineLimit(1)
                        }
                    }
                }
                .onDelete(perform: sessionManager.deleteSession)
            }
            .navigationTitle("历史会话")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: { showingAddSheet = true }) { Image(systemName: "plus") }
                }
            }
        } detail: {
            if let selected = sessionManager.selectedSession {
                // 利用 .id 强制隔离每个 Session 的界面状态
                ContentView(connection: sessionManager.getConnection(for: selected))
                    .id(selected.id)
            } else {
                VStack(spacing: 16) {
                    Image(systemName: "bolt.horizontal.fill")
                        .font(.system(size: 60))
                        .foregroundColor(.gray.opacity(0.5))
                    Text("请在左侧选择或新增一个会话")
                        .font(.headline)
                        .foregroundColor(.gray)
                }
            }
        }
        .sheet(isPresented: $showingAddSheet) {
            NavigationStack {
                Form {
                    TextField("会话名称 (如: 本地测试)", text: $newSessionName)
                    TextField("WebSocket URL", text: $newSessionUrl)
                        .autocapitalization(.none)
                        .keyboardType(.URL)
                }
                .navigationTitle("新增会话")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { showingAddSheet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            sessionManager.addNewSession(name: newSessionName, url: newSessionUrl)
                            newSessionName = ""
                            newSessionUrl = "ws://"
                            showingAddSheet = false
                        }
                        .disabled(newSessionName.isEmpty || newSessionUrl.count <= 5)
                    }
                }
            }
            .presentationDetents([.medium])
        }
    }
}

// MARK: - 2. 聊天详情页
struct ContentView: View {
    @ObservedObject var connection: WSConnection
    @State private var inputText = ""
    @FocusState private var isInputFocused: Bool
    
    var body: some View {
        VStack(spacing: 0) {
            // 消息列表
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(connection.messages) { message in
                            MessageRow(message: message)
                                .id(message.id)
                        }
                        // 永远的底部锚点
                        Color.clear.frame(height: 1).id("BottomAnchor")
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
                .onTapGesture { isInputFocused = false }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: connection.messages.count) { _ in
                    DispatchQueue.main.async {
                        withAnimation(.easeOut(duration: 0.25)) {
                            proxy.scrollTo("BottomAnchor", anchor: .bottom)
                        }
                    }
                }
                .onAppear {
                    if !connection.messages.isEmpty {
                        proxy.scrollTo("BottomAnchor", anchor: .bottom)
                    }
                }
            }
            
            Divider()
            
            // 底部高级玻璃质感输入框
            TextField("输入消息，按回车发送...", text: $inputText)
                .textFieldStyle(.plain)
                .submitLabel(.send)
                .focused($isInputFocused)
                .onSubmit {
                    guard !inputText.isEmpty && connection.isConnected else { return }
                    connection.sendMessage(inputText)
                    inputText = ""
                    isInputFocused = true
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color.primary.opacity(0.1), lineWidth: 0.5)
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color(UIColor.systemBackground))
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // 居中标题：状态点 + 域名
            ToolbarItem(placement: .principal) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(connection.isConnected ? Color.green : Color.red)
                        .frame(width: 8, height: 8)
                    Text(connection.displayTitle).font(.headline)
                }
            }
            // 右上角：手动控制与清屏
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button(action: { connection.isConnected ? connection.disconnect() : connection.connect() }) {
                        Label(connection.isConnected ? "断开连接" : "连接", systemImage: connection.isConnected ? "xmark.circle" : "play.circle")
                    }
                    Button(role: .destructive, action: { connection.clearHistory() }) {
                        Label("清空历史记录", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .onAppear {
            if !connection.isConnected { connection.connect() }
            // 完美顺滑的焦点获取延迟
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                isInputFocused = true
            }
        }
    }
}

// MARK: - 3. 单条消息气泡
struct MessageRow: View {
    let message: WSMessage
    
    var body: some View {
        HStack {
            if message.isOutgoing { Spacer() }
            
            VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 4) {
                Text(message.content)
                    .padding(10)
                    .background(backgroundColor)
                    .foregroundColor(textColor)
                    .cornerRadius(12)
                    .font(message.isSystemMessage ? .footnote : .body)
                    .textSelection(.enabled) // 允许长按复制
                
                Text(message.timeString)
                    .font(.caption2)
                    .foregroundColor(.gray)
            }
            
            if !message.isOutgoing { Spacer() }
        }
    }
    
    private var backgroundColor: Color {
        if message.isSystemMessage { return Color.yellow.opacity(0.3) }
        return message.isOutgoing ? Color.blue : Color(UIColor.systemGray5)
    }
    
    private var textColor: Color {
        if message.isSystemMessage { return .primary }
        return message.isOutgoing ? .white : .primary
    }
}
