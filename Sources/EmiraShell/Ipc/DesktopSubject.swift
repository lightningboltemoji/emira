import Foundation
import EmiraCore
import EmiraProtocol

// Here rather than beside the schema in `EmiraProtocol`: the schema is a contract anyone can decode, and
// the `State` it's read off is the shell's.
//
// A column is named off its natural geometry, with no animation applied, so the name can't flicker while
// the column resizes.

extension DesktopStatus {

    /// A display's name is the state's own, the one a `[[display]]` block matches.
    public init(state: State, name: (String) -> String) {
        let focused = state.world.focusedWindow
        func window(_ id: WindowId) -> Window? {
            state.world.windows[id].map {
                Window(id: id, app: name($0.bundleId), bundle: $0.bundleId, focused: id == focused)
            }
        }

        let displays = state.monitors.ids.compactMap { monitor -> Display? in
            guard let shown = state.monitors.shown(on: monitor) else { return nil }
            let layout = state.workspaces[shown]
            let frames = state.metrics(of: monitor).map {
                layout.naturalFrames(scrollOffset: 0, metrics: $0)
            } ?? [:]
            let columns = layout.columns.compactMap { column -> Column? in
                let windows = column.windowIds.compactMap(window)
                guard !windows.isEmpty else { return nil }
                let named = NamesModel.largest(
                    of: GuideInput.Column(id: column.id, windows: windows.map {
                        GuideInput.Window(id: $0.id, bundleId: $0.bundle)
                    }),
                    in: frames)
                return Column(id: column.id, focused: windows.contains(where: \.focused),
                              app: name(named), windows: windows)
            }
            let bands = state.world.pinBands(on: monitor)
            let pins = PinSide.allCases.compactMap { side in
                bands[side].flatMap { window($0.window) }.map { Pin(side: side, window: $0) }
            }
            let record = state.world.monitor(monitor)
            return Display(id: Self.key(monitor), name: record?.name ?? "",
                           main: record?.isMain ?? false,
                           focused: state.monitors.focused == monitor,
                           workspace: shown, layout: layout.kind, columns: columns, pins: pins)
        }

        let onScreen = Set(state.monitors.ids.compactMap { state.monitors.shown(on: $0) })
        let named = Set(state.workspaces.occupied).union(onScreen)
        let workspaces = WorkspaceName.all.filter(named.contains).map { address in
            Workspace(name: address, display: state.monitors.monitor(of: address).map(Self.key),
                      shown: onScreen.contains(address),
                      windows: state.workspaces[address].allWindowIds.count)
        }

        let open = state.openDrawer
        let drawers = state.world.drawers.sorted { $0.key < $1.key }.compactMap { drawer, id in
            window(id).map { held in
                Drawer(name: drawer, window: held,
                       display: open.flatMap { $0.name == drawer ? Self.key($0.monitor) : nil })
            }
        }

        self.init(moving: state.motion.needsFrames,
                  focus: state.world.focusedWindowState.map { focus in
                      Self.focus(of: focus, in: state, name: name)
                  },
                  displays: displays, workspaces: workspaces, drawers: drawers)
    }

    private static func focus(of window: WindowState, in state: State,
                              name: (String) -> String) -> Focus {
        let workspace = state.workspaces.workspace(of: window.id)
        let monitor = workspace.flatMap { state.monitors.monitor(of: $0) }
            ?? state.display(showing: window.id)
        return Focus(display: monitor.map(key), workspace: workspace, window: window.id,
                     app: name(window.bundleId), bundle: window.bundleId)
    }

    /// A display as the schema names it: its number, as text, so nobody does arithmetic on it.
    static func key(_ monitor: MonitorId) -> String { String(monitor.raw) }
}
