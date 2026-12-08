import QtQuick
import Quickshell
import Quickshell.Wayland

ShellRoot {
    PanelWindow {
        anchors { top: true }
        margins { top: 44 }
        implicitWidth: 360
        implicitHeight: 64
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        focusable: false
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "face-unlock-notice"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

        Rectangle {
            anchors.fill: parent
            color: "#101010"
            border.color: "#e8e8e8"
            border.width: 1
            radius: 0

            Text {
                anchors.centerIn: parent
                text: "Face unlock successful"
                color: "#f2f2f2"
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 18
            }
        }

        Timer {
            interval: 4000
            running: true
            repeat: false
            onTriggered: Qt.quit()
        }
    }
}
