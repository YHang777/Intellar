package com.uhg0.ar_flutter_plugin_2

import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sin

internal data class TileSize(val wall: Boolean, val width: Double, val height: Double) {
    val depth get() = if (wall) 0.05 else height
    val verticalSpan get() = if (wall) height else 0.025
}

internal data class TileFootprint(
    val size: TileSize, val x: Double, val baseY: Double, val z: Double, val yaw: Double
) {
    private fun projectedRadius(axis: Double) =
        (size.width * abs(cos(axis - yaw)) + size.depth * abs(sin(axis - yaw))) / 2

    fun overlaps(other: TileFootprint): Boolean {
        val tolerance = 0.03
        val verticalTolerance = 0.002
        if (baseY >= other.baseY + other.size.verticalSpan - verticalTolerance ||
            other.baseY >= baseY + size.verticalSpan - verticalTolerance) return false

        val axes = doubleArrayOf(yaw, yaw + Math.PI / 2, other.yaw, other.yaw + Math.PI / 2)
        return axes.none { axis ->
            val separation = abs((x - other.x) * cos(axis) - (z - other.z) * sin(axis))
            separation >= projectedRadius(axis) + other.projectedRadius(axis) - tolerance
        }
    }
}
