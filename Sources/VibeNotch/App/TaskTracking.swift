import Foundation

/// Background commands of chats: each one's process is found among the agent's children, watched
/// until it exits (kqueue, no polling), and checked a few times for listening ports — a server is
/// shown with the ports and is not waited for. Background subagents run inside the agent; their
/// end comes from a hook. (The app delegate lives as long as the app: plain `self` captures.)
extension AppDelegate {
    func startTaskTracking() {
        store.onTaskStarted = { [weak self] key, task in
            guard task.type == "shell" else { return }   // subagents and Monitors run inside the agent
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self?.findProcess(key: key, taskId: task.id, attempt: 0) }
        }
        ports.owners = { [weak self] in self?.store.taskOwners ?? [:] }
        ports.onScan = { [weak self] found in
            var byTask: [String: (key: String, id: String, ports: [Int])] = [:]
            for p in found {
                guard let key = p.taskKey, let id = p.taskId else { continue }
                byTask[key + "#" + id, default: (key, id, [])].ports.append(p.port)
            }
            for t in byTask.values { self?.store.setTaskPorts(key: t.key, id: t.id, ports: t.ports.sorted()) }
        }
    }

    private func isRunning(key: String, taskId: String) -> Bool {
        store.session(key)?.tasks.contains { $0.id == taskId } ?? false
    }

    private func findProcess(key: String, taskId: String, attempt: Int) {
        guard isRunning(key: key, taskId: taskId), let agent = store.session(key)?.pid else { return }
        DispatchQueue.global(qos: .utility).async {
            let pid = ProcessTree.taskProcess(agent: agent, taskId: taskId)
            DispatchQueue.main.async {
                guard let pid else {
                    // Not spawned yet: try a few more times. Still nothing: a command is not running.
                    if attempt < 3 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5 * Double(1 << attempt)) {
                            self.findProcess(key: key, taskId: taskId, attempt: attempt + 1)
                        }
                    } else if self.store.session(key)?.tasks.first(where: { $0.id == taskId })?.type == "shell" {
                        self.store.dropTask(key: key, id: taskId)
                    }
                    return
                }
                self.store.setTaskProcess(key: key, id: taskId, pid: pid)
                self.processes.watch(pid: pid) { self.store.taskEnded(key: key, id: taskId) }
                // Servers take a moment to bind: a few checks after the start, then only when the panel opens.
                for delay in [2.0, 10, 30, 90] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.checkPorts(key: key, taskId: taskId, pid: pid) }
                }
            }
        }
    }

    private func checkPorts(key: String, taskId: String, pid: Int32) {
        guard isRunning(key: key, taskId: taskId), store.session(key)?.tasks.first(where: { $0.id == taskId })?.isServer == false else { return }
        DispatchQueue.global(qos: .utility).async {
            let ports = ProcessTree.treePorts(pid)
            guard !ports.isEmpty else { return }
            DispatchQueue.main.async { self.store.setTaskPorts(key: key, id: taskId, ports: ports) }
        }
    }
}
