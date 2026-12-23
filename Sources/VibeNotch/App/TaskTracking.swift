import Foundation

/// Background commands of chats: each one's process is found among the agent's children, watched
/// until it exits (kqueue, no polling), and checked a few times for listening ports — a server keeps
/// its port, is shown with it and is not waited for. Background subagents run inside the agent; their
/// end comes from a hook. (The app delegate lives as long as the app: plain `self` captures.)
extension AppDelegate {
    func startTaskTracking() {
        store.onTaskStarted = { [weak self] key, task in
            guard task.type == "shell" else { return }   // subagents and Monitors run inside the agent
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self?.findProcess(key: key, taskId: task.id, attempt: 0) }
        }
        ports.owners = { [weak self] in self?.store.taskOwners ?? [:] }
        ports.onScan = { [weak self] found in
            guard let self else { return }
            for (pid, t) in store.taskOwners {
                let now = Set(found.filter { $0.taskKey == t.key && $0.taskId == t.id }.map(\.port))
                if now != Set(task(t.key, t.id)?.ports ?? []) { checkPorts(key: t.key, taskId: t.id, pid: pid) }
            }
        }
    }

    private func task(_ key: String, _ id: String) -> RunningTask? { store.session(key)?.tasks.first { $0.id == id } }

    private func findProcess(key: String, taskId: String, attempt: Int) {
        guard task(key, taskId) != nil, let agent = store.session(key)?.pid else { return }
        DispatchQueue.global(qos: .utility).async {
            let pid = ProcessTree.taskProcess(agent: agent, taskId: taskId)
            DispatchQueue.main.async {
                guard let pid else {
                    // Not spawned yet: try a few more times. Still nothing: a command is not running.
                    if attempt < 3 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5 * Double(1 << attempt)) {
                            self.findProcess(key: key, taskId: taskId, attempt: attempt + 1)
                        }
                    } else if self.task(key, taskId)?.type == "shell" {
                        self.store.dropTask(key: key, id: taskId)
                    }
                    return
                }
                self.store.setTaskProcess(key: key, id: taskId, pid: pid)
                self.processes.watch(pid: pid) { self.store.taskEnded(key: key, id: taskId) }
                // Servers take a moment to bind: a few checks after the start, then only when the panel opens.
                for delay in [2.0, 10, 30, 90, 300] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.checkPorts(key: key, taskId: taskId, pid: pid) }
                }
            }
        }
    }

    /// A port still there a few seconds later: a test run that listened for a moment is no server.
    private func checkPorts(key: String, taskId: String, pid: Int32) {
        guard task(key, taskId) != nil else { return }
        let queue = DispatchQueue.global(qos: .utility)
        queue.async {
            let first = ProcessTree.treePorts(pid)
            queue.asyncAfter(deadline: .now() + (first.isEmpty ? 0 : 5)) {
                let ports = first.isEmpty ? [] : ProcessTree.treePorts(pid).filter(first.contains)
                DispatchQueue.main.async { self.store.setTaskPorts(key: key, id: taskId, ports: ports) }
            }
        }
    }
}
