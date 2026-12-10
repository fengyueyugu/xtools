import AppKit

let regular = CGRect(x: 0, y: 0, width: 1920, height: 1080)
let regularVisible = CGRect(x: 0, y: 80, width: 1920, height: 970)
let centered = MenuBarExpansionLayout(screen: regular, visible: regularVisible, barHeight: 30, anchorX: 1200,
                                      itemCount: 8, hasNotice: false)
precondition(centered.frame.midX == 1200)
precondition(centered.frame.maxY == regularVisible.maxY - 7 && regularVisible.contains(centered.frame))
precondition(centered.columns > 1)

let notched = CGRect(x: 1920, y: -982, width: 1512, height: 982)
let notchedVisible = CGRect(x: 1920, y: -982, width: 1512, height: 950)
let crowded = MenuBarExpansionLayout(screen: notched, visible: notchedVisible, barHeight: 33, anchorX: 3415,
                                     itemCount: 47, hasNotice: false)
let moreItems = MenuBarExpansionLayout(screen: notched, visible: notchedVisible, barHeight: 33, anchorX: 3430,
                                       itemCount: 140, hasNotice: false)
precondition(crowded.frame.maxY == -40 && notchedVisible.contains(crowded.frame))
precondition(crowded.frame.maxX == notchedVisible.maxX - 10)
precondition(crowded.frame.size == moreItems.frame.size)

let small = CGRect(x: -380, y: 1030, width: 380, height: 300)
let smallVisible = CGRect(x: -380, y: 1060, width: 380, height: 270)
let permission = MenuBarExpansionLayout(screen: small, visible: smallVisible, barHeight: 31, anchorX: -380,
                                        itemCount: 0, hasNotice: true)
let smallGrid = MenuBarExpansionLayout(screen: small, visible: smallVisible, barHeight: 31, anchorX: -380,
                                       itemCount: 47, hasNotice: false)
precondition(permission.frame.minX == smallVisible.minX + 10)
precondition(smallVisible.contains(permission.frame) && smallVisible.contains(smallGrid.frame))
precondition(permission.columns < centered.columns && smallGrid.frame.minY == smallVisible.minY)
print("Menu bar expansion placement, notch clearance, column count and scrolling bounds passed")
