pragma ComponentBehavior: Bound

import QtQuick
import qs
import qs.components
import qs.services
import qs.surfaces.launcher.pages.components
import "../../../lib/ColorUtils.js" as ColorUtils

BasePage {
    id: root

    placeHolder: "Search Bing wallpapers..."
    pageName: "Bing Wallpapers"
    pageIcon: "image"
    pageIconType: "phosphor"
    currentItemPrimaryActionName: "Set Wallpaper"
    currentItemSecondaryActionName: "Save Wallpaper"
    isLoading: root.imageLoadingCount > 0 || BingService.isLoading

    property var loadingSet: ({})
    readonly property int imageLoadingCount: Object.keys(loadingSet).length

    function setImageLoading(key, loading) {
        const has = key in loadingSet;
        if (loading === has)
            return;
        const copy = Object.assign({}, loadingSet);
        if (loading)
            copy[key] = true;
        else
            delete copy[key];
        loadingSet = copy; // reassign so bindings re-evaluate
    }

    searchbarActions: [dailyAutoApplyAction, refreshAction]

    property Component refreshAction: Component {
        StyledIconButton {
            iconName: "sync"
            enabled: !BingService.isLoading
            opacity: BingService.isLoading ? 0.35 : 1
            inactiveOpacity: 0.35
            implicitWidth: 42
            implicitHeight: 42
            onClicked: BingService.fetch()
        }
    }

    property Component dailyAutoApplyAction: Component {
        StyledIconButton {
            iconName: "routine"
            inactiveOpacity: GlobalSettings.bingDailyEnabled ? 1 : 0.35
            implicitWidth: 42
            implicitHeight: 42
            onClicked: GlobalSettings.bingDailyEnabled = !GlobalSettings.bingDailyEnabled
        }
    }

    onSearchTextChanged: {
        BingService.setQuery(root.searchText);
        gridView.positionViewAtBeginning();
    }

    Component.onCompleted: {
        BingService.activate();
        root.searchText = BingService.query;
    }

    function currentItem() {
        if (gridView.currentIndex !== -1)
            return BingService.items.get(gridView.currentIndex);
        return null;
    }

    function primaryAction() {
        BingService.primaryAction(currentItem());
    }

    function secondaryAction() {
        BingService.secondaryAction(currentItem());
    }

    function nextItem() {
        gridView.moveCurrentIndexRight();
    }
    function previousItem() {
        gridView.moveCurrentIndexLeft();
    }
    function upItem() {
        gridView.moveCurrentIndexUp();
    }
    function downItem() {
        gridView.moveCurrentIndexDown();
    }
    function leftItem() {
        gridView.moveCurrentIndexLeft();
    }
    function rightItem() {
        gridView.moveCurrentIndexRight();
    }
    function selectItem(index) {
        WallpaperService.setColorIndex(index + 1);
    }

    // Content
    Item {
        anchors.fill: parent

        GridView {
            id: gridView
            anchors.fill: parent
            model: BingService.items
            cellWidth: Math.floor(width / 3) & ~1
            cellHeight: cellWidth * 0.6
            clip: true
            focus: true

            header: Item {
                width: gridView.width
                visible: BingService.itemCount !== 0
                height: visible ? 32 : 0

                StyledText {
                    anchors.bottom: parent.bottom
                    anchors.bottomMargin: 8
                    anchors.left: parent.left
                    anchors.leftMargin: 8
                    text: "Bing wallpapers"
                    font.pixelSize: Theme.fontPixelSizes.small
                    font.weight: Font.DemiBold
                    color: Theme.colors.textSecondary
                    opacity: 0.5
                }
            }

            footer: Item {
                width: gridView.width
                height: 94
            }

            delegate: Item {
                id: itemDelegate
                required property int index
                required property var modelData

                readonly property string itemId: modelData.id ?? ""
                readonly property string itemState: modelData.state ?? "ready"
                readonly property bool isReady: itemState === "ready" && wallpaperImage.status === Image.Ready
                readonly property bool isFailed: itemState === "failed"
                readonly property bool isImageFinished: itemState === "ready" && (wallpaperImage.status === Image.Ready || wallpaperImage.status === Image.Error)

                onItemStateChanged: {
                    root.setImageLoading(itemDelegate.itemId, itemDelegate.itemState === "loading" || wallpaperImage.status === Image.Loading);

                    // Failed cells retry themselves while on screen (bounded by maxAutoRetries).
                    // Capture id/state by value: the delegate may be recycled before callLater fires.
                    const retryId = itemDelegate.itemId;
                    const retryState = itemDelegate.itemState;
                    Qt.callLater(() => {
                        if (retryState === "failed")
                            BingService.requestAutoRetry(retryId);
                    });
                }

                width: gridView.cellWidth
                height: gridView.cellHeight

                StyledRectangle {
                    id: wrapper
                    anchors.fill: parent
                    anchors.margins: 4
                    baseRadius: Theme.rounding.normal
                    color: "transparent"
                    readonly property bool isSelected: gridView.currentIndex === itemDelegate.index
                    readonly property bool isHovered: mouseArea.containsMouse

                    StyledClippingRectangle {
                        anchors.fill: parent
                        baseRadius: parent.radius + 0
                        color: ColorUtils.transparentize(Theme.colors.bgOverlay, 0.25)

                        Image {
                            id: wallpaperImage
                            anchors.fill: parent
                            source: itemDelegate.itemState === "ready" && itemDelegate.modelData.thumb !== "" ? "file://" + itemDelegate.modelData.thumb : ""
                            fillMode: Image.PreserveAspectCrop
                            asynchronous: true
                            cache: false
                            sourceSize.width: gridView.cellWidth * 2
                            sourceSize.height: gridView.cellHeight * 2
                            opacity: itemDelegate.isReady ? 1 : 0
                            visible: opacity > 0

                            readonly property bool loading: itemDelegate.itemState === "loading" || status === Image.Loading
                            onLoadingChanged: root.setImageLoading(itemDelegate.itemId, loading)
                            Component.onCompleted: root.setImageLoading(itemDelegate.itemId, loading)
                            Component.onDestruction: root.setImageLoading(itemDelegate.itemId, false)

                            Behavior on opacity {
                                NumberAnimation {
                                    duration: Theme.animations.duration.normal
                                    easing.type: Theme.animations.easing.outCubic
                                }
                            }
                        }

                        // Loading / failed overlay
                        StyledRectangle {
                            anchors.fill: parent
                            baseRadius: Theme.rounding.normal + 2
                            border.color: ColorUtils.transparentize(Theme.colors.borderDim, 0.72)
                            border.width: 1
                            color: ColorUtils.transparentize(Theme.colors.bgOverlay, 0.25)
                            visible: !itemDelegate.isImageFinished

                            ActivityIndicator {
                                size: 54
                                anchors.centerIn: parent
                                running: !itemDelegate.isFailed && !itemDelegate.isImageFinished
                            }

                            Column {
                                anchors.centerIn: parent
                                spacing: 4
                                visible: itemDelegate.isFailed

                                MaterialSymbol {
                                    iconName: "cloud_off"
                                    iconSize: 42
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    color: Theme.colors.textMuted
                                }

                                StyledText {
                                    text: "Tap to retry"
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    font.pixelSize: Theme.fontPixelSizes.normal
                                    color: Theme.colors.textMuted
                                }
                            }
                        }

                        Rectangle {
                            anchors.fill: parent
                            color: "transparent"
                            visible: itemDelegate.isReady

                            gradient: Gradient {
                                orientation: Gradient.Vertical
                                GradientStop {
                                    position: 0.4
                                    color: "transparent"
                                }
                                GradientStop {
                                    position: 1.0
                                    color: ColorUtils.transparentize(Theme.colors.bgBase, 0.85)
                                }
                            }

                            StyledText {
                                text: itemDelegate.modelData.badge !== "" ? `${itemDelegate.modelData.title} | ${itemDelegate.modelData.badge}` : itemDelegate.modelData.title
                                width: parent.width - 24
                                anchors.bottom: parent.bottom
                                anchors.bottomMargin: 10
                                anchors.horizontalCenter: parent.horizontalCenter
                                elide: Text.ElideMiddle
                                color: Theme.colors.textSecondary
                                font.pixelSize: Theme.fontPixelSizes.smaller
                                font.weight: Font.Medium
                            }
                        }
                    }

                    StyledRectangle {
                        anchors.fill: parent
                        color: "transparent"
                        baseRadius: wrapper.radius
                        border.width: (wrapper.isSelected || (itemDelegate.isReady && wrapper.isHovered)) ? 2 : 1
                        border.color: wrapper.isSelected ? Theme.colors.white : wrapper.isHovered ? ColorUtils.transparentize(Theme.colors.white, 0.35) : Theme.colors.borderDim
                    }

                    MouseArea {
                        id: mouseArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (itemDelegate.itemState === "failed") {
                                BingService.retryThumb(itemDelegate.itemId);
                                return;
                            }
                            gridView.currentIndex = itemDelegate.index;
                        }
                        onDoubleClicked: root.primaryAction()
                    }
                }
            }
        }

        EmptyState {
            anchors.fill: parent
            iconName: "image"
            text: BingService.query.trim() !== "" ? "No matching wallpapers" : "No Bing wallpapers available"
            visible: BingService.itemCount === 0 && !BingService.isLoading
        }

        AccentDots {}
    }
}
