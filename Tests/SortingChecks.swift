import Foundation
import CoreGraphics

@main
struct SortingChecks {
    static func main() throws {
        precondition(PreviewSwipe.resolve(x: 8, y: 95, predictedY: 115) == .close)
        precondition(PreviewSwipe.resolve(x: 2, y: -95, predictedY: -110) == .details)
        precondition(PreviewSwipe.resolve(x: 2, y: -42, predictedY: -210) == .details)
        precondition(PreviewSwipe.resolve(x: 80, y: 82, predictedY: 250) == nil)
        precondition(PreviewSwipe.resolve(x: 120, y: -12, predictedY: -180) == nil)
        precondition(PreviewSwipe.resolve(x: 1, y: 20, predictedY: 240) == nil)
        precondition(GallerySwipe.startsHorizontal(CGPoint(x: -18, y: 4)))
        precondition(GallerySwipe.startsHorizontal(CGPoint(x: 14, y: -3)))
        precondition(!GallerySwipe.startsHorizontal(.zero))
        precondition(!GallerySwipe.startsHorizontal(CGPoint(x: 14, y: 14)))
        precondition(!GallerySwipe.startsHorizontal(CGPoint(x: 3, y: -24)))
        precondition(GallerySwipe.destination(albums: false, x: -44, predictedX: -223, cancelled: false))
        precondition(!GallerySwipe.destination(albums: true, x: 101, predictedX: 110, cancelled: false))
        precondition(!GallerySwipe.destination(albums: false, x: -151, predictedX: -280, cancelled: true))
        precondition(GallerySwipe.destination(albums: true, x: 101, predictedX: 110, cancelled: true))
        precondition(!GallerySwipe.destination(albums: false, x: 151, predictedX: 230, cancelled: false))
        precondition(GallerySwipe.destination(albums: true, x: -151, predictedX: -230, cancelled: false))
        let drag = CGSize(width: -48, height: 5)
        precondition(GallerySwipe.direction(drag, predicted: CGSize(width: -224, height: 7)) == 1)
        precondition(GallerySwipe.direction(CGSize(width: 128, height: 20), predicted: .zero) == -1)
        precondition(GallerySwipe.direction(CGSize(width: 132, height: 140), predicted: .zero) == 0)
        precondition(GallerySwipe.direction(drag, predicted: .zero) == 0)
        precondition(GallerySwipe.direction(drag, predicted: CGSize(width: 224, height: 5)) == 0)
        let viewer = CGRect(x: 0, y: 100, width: 400, height: 600)
        let thumbnail = CGRect(x: 105, y: 215, width: 90, height: 90)
        let target = PreviewLanding(image: CGSize(width: 4000, height: 3000), viewer: viewer, thumbnail: thumbnail)
        precondition(target?.offset == CGSize(width: -50, height: -140))
        precondition(abs(target!.scale - 0.30) < 0.00001)
        let tall = PreviewLanding(image: CGSize(width: 1500, height: 3000), viewer: viewer, thumbnail: thumbnail)
        precondition(abs(tall!.scale - 0.30) < 0.00001)
        precondition(PreviewLanding(image: .zero, viewer: viewer, thumbnail: thumbnail) == nil)
        precondition(PreviewLanding(image: thumbnail.size, viewer: viewer, thumbnail: .zero) == nil)
        print("PASS — tab swipes, diagonal rejection, thumbnail alignment and fill scale")
        let sea = SceneWords.labels(for: "海")
        precondition(sea == SceneWords.labels(for: "大海"))
        precondition(!sea.isDisjoint(with: SceneWords.acceptedTags([("water_body", 0.34), ("ocean", 0.145)])))
        precondition(sea.isDisjoint(with: SceneWords.acceptedTags([("water_body", 0.8), ("lake", 0.9)])))
        precondition(sea.isDisjoint(with: ["seafood", "car_seat", "seal"]))
        precondition(SceneWords.labels(for: "日期").isEmpty)
        precondition(SceneWords.labels(for: "猫").contains("cat"))
        print("PASS — preview gestures and image labels")
        precondition(PagingAxis.lock(x: 2, y: 1) == nil)
        precondition(PagingAxis.lock(x: 8, y: 16) == .vertical)
        precondition(PagingAxis.lock(x: 25, y: -7) == .horizontal)
        precondition(AssetBatch([]) == nil && AssetBatch(["a","a"]) == nil)
        var batch = ["a"]
        let frozen = AssetBatch(batch)
        batch.append("b")
        precondition(frozen?.ids == ["a"])
        var edit = MediaAdjustments()
        let rect = CGRect(x: 10, y: 20, width: 800, height: 600)
        precondition(edit.cropRect(rect) == rect)
        edit.ratio = 1
        precondition(edit.cropRect(rect) == CGRect(x: 110, y: 20, width: 600, height: 600))
        edit.zoom = 2
        edit.horizontal = 1
        edit.vertical = 0
        precondition(edit.cropRect(rect) == CGRect(x: 510, y: 320, width: 300, height: 300))
        let frames = Dictionary(uniqueKeysWithValues: (0..<12).map { i in
            (String(i), CGRect(x: (i % 4) * 100, y: (i / 4) * 100, width: 98, height: 98))
        })
        var sweep = SweepSelection()
        var checked: Set<String> = ["8"]
        precondition(!sweep.begin(at: CGPoint(x: 99, y: 10), frames: frames, selected: checked))
        precondition(sweep.begin(at: CGPoint(x: 30, y: 30), frames: frames, selected: checked))
        sweep.move(to: CGPoint(x: 387, y: 50), frames: frames, selection: &checked)
        precondition(checked == ["0","1","2","3","8"])
        sweep.move(to: CGPoint(x: 374, y: 155), frames: frames, selection: &checked)
        sweep.move(to: CGPoint(x: 10, y: 155), frames: frames, selection: &checked)
        sweep.move(to: CGPoint(x: 380, y: 155), frames: frames, selection: &checked)
        precondition(checked == Set((0..<9).map(String.init)))
        precondition(sweep.begin(at: CGPoint(x: 370, y: 150), frames: frames, selected: checked))
        sweep.move(to: CGPoint(x: 1, y: 170), frames: frames, selection: &checked)
        precondition(checked == ["0","1","2","3","8"])
        precondition(TimelineFilter.looksLikeCameraPhoto("img_8132.HEIC"))
        precondition(TimelineFilter.looksLikeCameraPhoto("DSC_8429.JPG"))
        precondition(!TimelineFilter.looksLikeCameraPhoto("Screenshot 2026-12.png"))
        print("PASS — fast sweep, multi-row, reversal, deselect and camera filenames")
        print("PASS — axis lock, batch validation, crop")
        precondition(AssetBatch((0..<10000).map(String.init))?.ids.count == 10000)
        let calendar = Calendar(identifier: .gregorian)
        func day(_ year: Int, _ month: Int, _ day: Int) -> PhotoDay {
            let date = calendar.date(from: DateComponents(year: year, month: month, day: day))!
            return PhotoDay(date, calendar: calendar)
        }
        let now = day(2026, 12, 9)
        precondition(day(2025, 12, 9).isAnniversary(of: now))
        precondition(!now.isAnniversary(of: now))
        precondition(!day(2025, 11, 9).isAnniversary(of: now))
        precondition(!day(2027, 12, 9).isAnniversary(of: now))
        precondition(!day(2026, 1, 1).isAnniversary(of: day(2027, 1, 1), before: 2026))
        precondition(day(2025, 12, 31).isAnniversary(of: day(2025, 12, 31), before: 2026))
        precondition(day(2020, 2, 29).isAnniversary(of: day(2024, 2, 29)))
        precondition(!day(2020, 2, 29).isAnniversary(of: day(2025, 2, 28)))
        precondition(day(2024, 1, 12).monthDay != day(2024, 11, 2).monthDay)
        precondition(now.title(.month) == "2026年12月" && now.title(.year) == "2026年")
        precondition(now.title(.day) == "2026年12月9日" && now.title(.flat).isEmpty)
        precondition(now.matches("12月9日") && now.matches("2026/12/09") && !now.matches("2025"))
        let sizes = (0...100).map { ThumbnailZoom(0.2 + Double($0) / 2500) }
        precondition(Set(sizes.map { $0.side(in: 402) }).count == 101)
        precondition(ThumbnailZoom(0.25).columns == 4 && ThumbnailZoom(0.26).columns == 3)
        precondition(ThumbnailZoom(0.25).pixelSide(width: 402, displayScale: 3) == 320)
        precondition(ThumbnailZoom(0.25).pixelSide(width: 375, displayScale: 2) == 224)
        precondition(ThumbnailZoom(0.5).pixelSide(width: 402, displayScale: 3) == 640)
        precondition(ThumbnailZoom(1.0 / 15).pixelSide(width: 402, displayScale: 3) == 64)
        precondition(ThumbnailZoom(0.10).pixelSide(width: 440, displayScale: 3) == 64)
        precondition(ThumbnailZoom(0.44).snapped.columns == 2)
        precondition(ThumbnailZoom(0.36).snapped.columns == 3)
        for width in [320.0, 375, 402, 440] {
            let levels = (0...100).map { step in
                ThumbnailZoom(Double(step) / 200).pixelSide(width: width, displayScale: 3)
            }
            precondition(levels == levels.sorted() && Set(levels).count <= 7)
            for step in 1...550 {
                let layout = ThumbnailZoom(Double(step) / 1000).snapped
                let gaps = Double(layout.columns - 1) * ThumbnailZoom.gap
                precondition((2...15).contains(layout.columns))
                precondition(abs(layout.side(in: width) * Double(layout.columns) + gaps - width) < 0.001)
                precondition(layout.fraction == layout.snapped.fraction)
            }
        }
        precondition(ThumbnailZoom(0.23).fraction == 0.23)
        precondition(ThumbnailZoom(0.23).overshoot == 1)
        precondition(ThumbnailZoom(0.9).overshoot > 1 && ThumbnailZoom(0.9).fraction == 0.5)
        precondition(ThumbnailZoom(0.05).overshoot < 1 && ThumbnailZoom(0.05).columns == 15)
        for mode in TimelineMode.allCases {
            precondition(ThumbnailZoom(1.0 / 9).grouping(mode) == mode)
            precondition(ThumbnailZoom(0.1).grouping(mode) == .flat)
            precondition(ThumbnailZoom(0.05).grouping(mode) == .flat)
        }
        precondition(MovieScrub.position(from: 45, translation: 0, width: 200, duration: 100) == 45)
        precondition(MovieScrub.position(from: 45, translation: 20, width: 200, duration: 100) == 55)
        precondition(MovieScrub.position(from: 45, translation: -20, width: 200, duration: 100) == 35)
        precondition(MovieScrub.position(from: 45, translation: 190, width: 200, duration: 100) == 100)
        precondition(MovieScrub.position(from: 45, translation: -190, width: 200, duration: 100) == 0)
        for size in sizes {
            precondition((size.side(in: 402) + ThumbnailZoom.gap) * Double(size.columns) <= 403.50001)
        }
        var selection: Set<String> = ["a", "c"]
        selection.toggleGroup(["a", "b"])
        precondition(selection == ["a", "b", "c"])
        selection.toggleGroup(["a", "b"])
        precondition(selection == ["c"])
        print("PASS — timeline, date search, memories, pinch, selection")
        print("PASS — frozen batches, 10,000 items")
        let sourceBox = CGRect(x: 0, y: 0, width: 800, height: 600)
        for box in [sourceBox, CGRect(x: 12, y: 16, width: 600, height: 800)] {
            var moving = MediaAdjustments()
            moving.moveCrop(in: box, by: CGSize(width: 30, height: 60))
            precondition(moving.cropRect(box) == box)
            moving.zoom = 2
            moving.ratio = 1
            let centered = moving.cropRect(box)
            // Screen y increases downwards, while Core Image y increases upwards.
            moving.moveCrop(in: box, by: CGSize(width: 50, height: 75))
            precondition(moving.cropRect(box) == centered.offsetBy(dx: 50, dy: -75))
            moving.moveCrop(in: box, by: CGSize(width: -2000, height: 2000))
            precondition(moving.cropRect(box).origin == box.origin)
            moving.moveCrop(in: box, by: CGSize(width: 2000, height: -2000))
            precondition(moving.cropRect(box).maxX == box.maxX && moving.cropRect(box).maxY == box.maxY)
            precondition(moving.cropRect(box).size == centered.size)
        }
        for left in [false, true] {
            for top in [false, true] {
                var crop = MediaAdjustments()
                crop.resizeCorner(in: sourceBox, left: left, top: top, dx: 0.25, dy: 0.5, initial: MediaAdjustments())
                let rect = crop.cropRect(sourceBox)
                precondition(rect == CGRect(x: left ? 200 : 0, y: top ? 0 : 300, width: 600, height: 300))
                let first = crop
                crop.resizeCorner(in: sourceBox, left: left, top: top, dx: -0.125, dy: -0.5, initial: first)
                let second = crop.cropRect(sourceBox)
                precondition(abs(second.minX - (left ? 125 : 0)) < 0.001)
                precondition(abs(second.minY - (top ? 0 : 150)) < 0.001)
                precondition(abs(second.width - 675) < 0.001 && abs(second.height - 450) < 0.001)
                let enlarged = crop
                crop.resizeCorner(in: sourceBox, left: !left, top: !top, dx: 0.2, dy: 0.2, initial: enlarged)
                let third = crop.cropRect(sourceBox)
                precondition(abs(third.minX - (left ? 125 : 135)) < 0.001)
                precondition(abs(third.minY - (top ? 90 : 150)) < 0.001)
                precondition(abs(third.height - 360) < 0.001)
            }
        }
        var pinch = MediaAdjustments()
        pinch.magnifyCrop(in: sourceBox, by: 2, anchor: CGPoint(x: 0.25, y: 0.75))
        precondition(pinch.cropRect(sourceBox) == CGRect(x: 100, y: 75, width: 400, height: 300))
        pinch.magnifyCrop(in: sourceBox, by: 0.5, anchor: CGPoint(x: 0.25, y: 0.75))
        precondition(pinch == MediaAdjustments())
        var edge = MediaAdjustments()
        edge.resizeCorner(in: sourceBox, left: false, top: false, dx: 0.25, dy: 0, initial: MediaAdjustments())
        precondition(edge.cropRect(sourceBox) == CGRect(x: 0, y: 0, width: 600, height: 600))
        var fixed = MediaAdjustments()
        fixed.exposure = 0.7
        fixed.cropPreset = "1:1"
        fixed.ratio = 1
        let start = fixed
        fixed.resizeCorner(in: sourceBox, left: true, top: false, dx: 0.35, dy: 0.1, initial: start, lockedRatio: 1)
        let square = fixed.cropRect(sourceBox)
        precondition(abs(square.width - square.height) < 0.001)
        precondition(abs(square.maxX - start.cropRect(sourceBox).maxX) < 0.001)
        precondition(abs(square.maxY - start.cropRect(sourceBox).maxY) < 0.001)
        let previous = fixed
        fixed.resizeCorner(in: sourceBox, left: true, top: false, dx: -0.1, dy: -0.1,
                           initial: previous, lockedRatio: 1)
        let expanded = fixed.cropRect(sourceBox)
        precondition(expanded.width > square.width && abs(expanded.maxY - square.maxY) < 0.001)
        precondition(abs(expanded.maxX - square.maxX) < 0.001)
        fixed.turns = 3
        fixed.rotation = -15
        fixed.keystoneX = 0.2
        fixed.mirrored = true
        fixed.resetCrop()
        var expectedCropReset = MediaAdjustments()
        expectedCropReset.exposure = 0.7
        precondition(fixed == expectedCropReset)
        print("PASS — four free corners, locked crop and independent crop reset")
        var styleHistory = EditHistory(MediaAdjustments())
        styleHistory.begin()
        var styled = MediaAdjustments()
        for point in [CGPoint(x: 0.1, y: 0.4), CGPoint(x: -1, y: 2), CGPoint(x: 1, y: 0)] {
            styled.look.move(to: point)
            styleHistory.set(styled)
        }
        styleHistory.finish()
        precondition(styled.look.color == 100 && styled.look.tone == 100)
        precondition(styled.look.point == CGPoint(x: 1, y: 0))
        styleHistory.undo()
        precondition(styleHistory.value == MediaAdjustments() && !styleHistory.canUndo)
        styleHistory.redo()
        precondition(styleHistory.value == styled)
        styled.look = PhotoLook(preset: .gold, tone: -31, color: 64, intensity: 47)
        let data = try JSONEncoder().encode(styled)
        let decodedStyle = try JSONDecoder().decode(MediaAdjustments.self, from: data)
        precondition(decodedStyle == styled)
        styled.look = PhotoLook()
        let legacy = try JSONEncoder().encode(styled)
        let original = try JSONDecoder().decode(MediaAdjustments.self, from: legacy)
        precondition(original == MediaAdjustments() && original.look.isNeutral)
        print("PASS — style coordinates, single-step undo, redo and coding")
        var history = EditHistory(MediaAdjustments())
        history.begin()
        for i in 1...100 {
            var value = history.value
            value.rotation = Double(i) * 0.1
            history.set(value)
        }
        history.finish()
        history.undo()
        precondition(!history.canUndo && history.value == MediaAdjustments())
        history.redo()
        precondition(history.value.rotation == 10 && !history.canRedo)
        history.undo()
        var branch = history.value
        branch.mirrored = true
        history.set(branch)
        precondition(!history.canRedo)
        let mark = EditorMark(tool: .pen, points: [.zero, CGPoint(x: 1, y: 1)])
        precondition(mark.hits(CGPoint(x: 0.5, y: 0.5)))
        precondition(!mark.hits(CGPoint(x: 0.1, y: 0.8)))
        branch.marks = [mark]
        let decoded = try JSONDecoder().decode(MediaAdjustments.self, from: JSONEncoder().encode(branch))
        precondition(decoded == branch)
        print("PASS — continuous undo, redo branching, mark hit testing and edit metadata")
    }
}
