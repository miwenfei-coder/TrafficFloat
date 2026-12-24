# 玻璃背光（2026-11-17）

## 本次实现

- 保留 `WindowFrostSurface` 的原生 `.behindWindow`、固定 `.active` 和 `.darkAqua`。真实桌面模糊不改回交互式 Liquid Glass。
- 删除圈内/表面独立发光小圆点、固定白色反光描边。
- `GlassLightField.swift`：同一虚拟光源计算小范围扩散光、广域柔光、位置相关的边缘聚光。使用圆角矩形距离场和法线；靠灯的边缘亮、远处弱。没有整圈等亮描边。
- `GlassBacklightSurface.swift`：圈的实际布局 anchor 确定光源位置；所有虚拟光在原生磨砂之上、白色额度线和文字之下合成。
- 灯图按每盏灯的位置/颜色/玻璃尺寸/圆角/屏幕倍率缓存。呼吸只改变该灯整张图的 opacity，所以内部散射与边缘同步；不通过 SwiftUI Timer 逐帧算图。
- 尊重“减少动态效果”：保留静态光，停呼吸动画。空闲不画灯，也不遗留小灰点。未改变实际 Agent 状态归属逻辑，原监测不确定性仍存在。
- 中性底色使用很淡的白色提亮，不依赖一条固定的白色高光来掩盖灯光效果。

## 参考与边界

原创实现，未引入第三方依赖、未复制其整套源码。借鉴：

- https://github.com/samasante/liquid-glass/blob/main/src/displacement.ts ：距离场、方向性边缘受光、内柔光衰减。
- https://github.com/ybouane/liquidglass/blob/main/src/shaders.ts ：曲面法线与内外光学响应分离的思路。

这是对“玻璃后有灯”的程序化视觉近似，不是完整的物理光线追踪，也没有获取桌面纹理做自定义折射。系统磨砂负责真实背景，自绘层负责虚拟灯光。不要把该层称为真实桌面折射验收。

## 可重复检查

在项目目录中执行（所有产物只写 `build/`）：

```sh
mkdir -p build/backlight-check build/frost-check
swiftc -O Sources/TrafficFloat/GlassLightField.swift \
  Sources/TrafficFloat/GlassBacklightSurface.swift \
  Sources/TrafficFloat/WindowFrostSurface.swift \
  scripts/check-glass-backlight.swift \
  -o build/backlight-check/check-glass-backlight
build/backlight-check/check-glass-backlight

swiftc Sources/TrafficFloat/WindowFrostSurface.swift \
  scripts/check-window-frost.swift -o build/frost-check/check-window-frost
build/frost-check/check-window-frost
swift test
```

背光脚本只提供 `AgentLightState` 状态名 stub，不验证真实任务监测。检查光源/边缘耦合、距离衰减、圆角透明、预乘 alpha、缓存复用、单灯失效、尺寸变化、呼吸节奏、减少动态效果、熄灯清理、背景点击穿透，以及屏幕外真实 SwiftUI anchor 到原生灯层的连接。

截至本次：上述两项独立检查和22项核心测试通过；编译有既有 Text 加号弃用警告。只读审查未发现阻断，指出的全灯重复重算问题已改为逐灯缓存。

## 还需人工验收

- 实际亮度与玻璃后的灯感，是否比表面小圆点自然。
- 光源附近上下边缘是否同色受光，远处不形成整圈亮线。
- 点击/按住/松开/拖动时磨砂底色是否仍一致。
- 展开/收起、多灯和浅/深桌面是否正常。
- 长时间实际 CPU/GPU 开销。本次没有做正式性能或肉眼视觉验收。

旧版本通过安装前重命名备份保留；本次没有提交或推送 Git，也没有改动 FlClash/Magpie 配置。
