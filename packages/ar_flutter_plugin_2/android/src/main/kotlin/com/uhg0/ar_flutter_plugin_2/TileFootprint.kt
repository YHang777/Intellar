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
    private fun projectedRadius(axis: Double, depth: Double = size.depth) =
        (size.width * abs(cos(axis - yaw)) + depth * abs(sin(axis - yaw))) / 2

    private fun separated(other: TileFootprint, tolerance: Double, depth: Double? = null): Boolean {
        val axes = doubleArrayOf(yaw, yaw + Math.PI / 2, other.yaw, other.yaw + Math.PI / 2)
        return axes.any { axis ->
            val separation = abs((x - other.x) * cos(axis) - (z - other.z) * sin(axis))
            separation >= projectedRadius(axis, depth ?: size.depth) +
                other.projectedRadius(axis, depth ?: other.size.depth) - tolerance
        }
    }

    fun overlaps(other: TileFootprint): Boolean {
        val tight = 0.005
        if (!size.wall && !other.size.wall) {
            // Two floor estimates of the same floor can sit a few cm apart.
            if (abs(baseY - other.baseY) >= 0.5) return false
            return !separated(other, tight)
        }
        if (size.wall && other.size.wall) {
            if (baseY >= other.baseY + other.size.height - tight ||
                other.baseY >= baseY + size.height - tight) return false
            val facing = cos(yaw - other.yaw)
            if (facing <= -0.7) return false
            // Same wall seen as slightly different planes: a panel a few cm
            // in front of another still covers it.
            return !separated(other, tight, if (facing >= 0.7) 0.6 else null)
        }
        val verticalTolerance = 0.002
        if (baseY >= other.baseY + other.size.verticalSpan - verticalTolerance ||
            other.baseY >= baseY + size.verticalSpan - verticalTolerance) return false
        return !separated(other, 0.03)
    }
}
