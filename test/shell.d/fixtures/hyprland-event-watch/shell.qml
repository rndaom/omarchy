import QtQuick
import Quickshell
import Quickshell.Io
import "services"

// Two stand-ins for Hyprland's event socket. The first closes its client and
// keeps listening, as Hyprland does to a client that fell behind. The second
// closes its client and stops listening, as Hyprland does on exit.
ShellRoot {
  id: root

  readonly property string resultPath: Quickshell.env("OMARCHY_QML_TEST_RESULT")
  readonly property string socketDir: resultPath.slice(0, resultPath.lastIndexOf("/"))
  property var failures: []
  property var aliveClients: []
  property var goneClients: []
  property int aliveDrops: 0
  property int goneDrops: 0
  // The watches connect once the servers are up.
  property bool listening: false

  function assertEqual(actual, expected, message) {
    if (actual !== expected) failures.push(message + ": expected " + expected + ", got " + actual)
  }

  function shellQuote(value) {
    return "'" + String(value).replace(/'/g, "'\\''") + "'"
  }

  function writeResult() {
    var payload = JSON.stringify({ ok: failures.length === 0, failures: failures })
    Quickshell.execDetached(["bash", "-lc", "printf '%s' " + shellQuote(payload) + " > " + shellQuote(resultPath)])
  }

  SocketServer {
    id: aliveServer
    active: true
    path: root.socketDir + "/alive.sock"
    handler: Socket {
      id: aliveClient
      Component.onCompleted: root.aliveClients.push(aliveClient)
    }
  }

  SocketServer {
    id: goneServer
    active: true
    path: root.socketDir + "/gone.sock"
    handler: Socket {
      id: goneClient
      Component.onCompleted: root.goneClients.push(goneClient)
    }
  }

  HyprlandEventWatch {
    socketPath: root.listening ? aliveServer.path : ""
    onDropped: root.aliveDrops++
  }

  HyprlandEventWatch {
    socketPath: root.listening ? goneServer.path : ""
    onDropped: root.goneDrops++
  }

  Timer {
    interval: 200
    running: true
    onTriggered: root.listening = true
  }

  Timer {
    interval: 700
    running: true
    onTriggered: {
      root.assertEqual(root.aliveClients.length, 1, "the watch connects once")
      root.assertEqual(root.goneClients.length, 1, "the second watch connects once")
      root.assertEqual(root.aliveDrops + root.goneDrops, 0, "a first connection is not a drop")
      root.aliveClients[0].connected = false
      goneServer.active = false
      if (root.goneClients.length > 0) root.goneClients[0].connected = false
      verdict.start()
    }
  }

  Timer {
    id: verdict
    interval: 1000
    onTriggered: {
      root.assertEqual(root.aliveDrops, 1, "a client closed by a server that still listens is reported once")
      root.assertEqual(root.aliveClients.length, 2, "the watch connected again")
      root.assertEqual(root.goneDrops, 0, "a server that went away is not reported")
      root.writeResult()
    }
  }
}
