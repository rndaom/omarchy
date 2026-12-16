import QtQuick
import Quickshell.Hyprland
import Quickshell.Io

// Notices when Hyprland has cut the shell off from its event socket.
//
// Hyprland closes an event client that falls too far behind, which happens to
// a shell stalled for a while (a saturated disk is enough). Quickshell does not
// connect again, and offers no way to ask it to, so from then on the window
// list, workspaces and focus stop updating and everything built on them goes
// with it: the dock, the window switcher, the launcher on a Super tap. Only a
// new shell process gets the events back.
//
// Quickshell does not say that its connection is gone either, so this keeps a
// connection of its own to the same socket. Both are read on the same thread
// and fall behind together, so losing this one means the other is lost too.
// Hyprland exiting closes it as well, which is why a drop only counts once
// the socket takes a new connection: that Hyprland is still there.
Item {
  id: root

  property string socketPath: Hyprland.eventSocketPath
  // How long to wait before reporting the same drop again. A restart is
  // refused while the session is locked, and nothing announces the unlock,
  // so the report repeats for as long as this shell is still the one running.
  property int repeatInterval: 60000

  signal dropped()

  // Connected at least once, so a first connection is not mistaken for one
  // that came back.
  property bool established: false
  property bool lost: false

  function reconnect() {
    watch.connected = false
    watch.connected = true
  }

  Socket {
    id: watch

    path: root.socketPath
    connected: root.socketPath !== ""

    // Read and discard, so this connection never falls behind on its own.
    parser: SplitParser {
      onRead: function(line) {}
    }

    onConnectionStateChanged: {
      if (watch.connected) {
        root.established = true
        if (root.lost && !repeat.running) {
          root.dropped()
          repeat.start()
        }
      } else if (root.established && !root.lost) {
        root.lost = true
        Qt.callLater(root.reconnect)
      }
    }
  }

  Timer {
    id: repeat

    interval: root.repeatInterval
    repeat: true
    onTriggered: root.dropped()
  }
}
