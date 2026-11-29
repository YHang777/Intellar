package com.uhg0.ar_flutter_plugin_2

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class TileFootprintTest {
    private val floor = TileFootprint(TileSize(false, 1.0, 1.0), 0.0, 0.0, 0.0, 0.0)
    private val wall = TileFootprint(TileSize(true, 0.6, 1.2), 0.0, 0.0, 0.0, 0.0)

    @Test fun floorDragAllowsTouchingEdgesAndChecksRotatedCorners() {
        assertFalse(floor.overlaps(floor.copy(x = 1.0)))
        assertTrue(floor.overlaps(floor.copy(x = 0.8)))
        assertTrue(floor.overlaps(floor.copy(x = 1.15, yaw = Math.PI / 4)))
        assertFalse(floor.overlaps(floor.copy(baseY = 2.0)))
    }

    @Test fun wallDragChecksActualPanelHeightAndCrossSurfaceIntersection() {
        assertTrue(wall.overlaps(wall.copy(baseY = 1.0)))
        assertFalse(wall.overlaps(wall.copy(baseY = 1.2)))
        assertTrue(wall.overlaps(floor))
        assertFalse(wall.overlaps(floor.copy(z = 0.526)))
        assertFalse(wall.overlaps(floor.copy(z = 0.5)))
        assertFalse(floor.overlaps(floor.copy(x = 0.98)))
    }
}
