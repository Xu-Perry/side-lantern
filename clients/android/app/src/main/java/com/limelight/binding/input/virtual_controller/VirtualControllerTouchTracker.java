package com.limelight.binding.input.virtual_controller;

import java.util.HashMap;
import java.util.HashSet;
import java.util.Iterator;
import java.util.Map;
import java.util.Set;

/**
 * Tracks active touch pointers owned by virtual controller elements without leaks across
 * multi-touch, cancellation, hide, and layout-refresh lifecycles.
 */
public final class VirtualControllerTouchTracker {
    private final Set<Integer> activePointerIds = new HashSet<>();
    private final Map<Object, Set<Integer>> pointersByOwner = new HashMap<>();

    public void onPointerDown(Object owner, int pointerId) {
        if (owner == null) {
            return;
        }
        activePointerIds.add(pointerId);
        Set<Integer> ownerSet = pointersByOwner.get(owner);
        if (ownerSet == null) {
            ownerSet = new HashSet<>();
            pointersByOwner.put(owner, ownerSet);
        }
        ownerSet.add(pointerId);
    }

    public void onPointerUp(Object owner, int pointerId) {
        activePointerIds.remove(pointerId);
        if (owner != null) {
            Set<Integer> ownerSet = pointersByOwner.get(owner);
            if (ownerSet != null) {
                ownerSet.remove(pointerId);
                if (ownerSet.isEmpty()) {
                    pointersByOwner.remove(owner);
                }
            }
            return;
        }
        // Fallback cleanup if owner was not supplied
        Iterator<Map.Entry<Object, Set<Integer>>> it = pointersByOwner.entrySet().iterator();
        while (it.hasNext()) {
            Set<Integer> ownerSet = it.next().getValue();
            ownerSet.remove(pointerId);
            if (ownerSet.isEmpty()) {
                it.remove();
            }
        }
    }

    public void onOwnerTouchEnded(Object owner) {
        if (owner == null) {
            return;
        }
        Set<Integer> ownerSet = pointersByOwner.remove(owner);
        if (ownerSet != null) {
            activePointerIds.removeAll(ownerSet);
        }
    }

    public void reset() {
        activePointerIds.clear();
        pointersByOwner.clear();
    }

    public int getActiveTouchCount() {
        return activePointerIds.size();
    }

    public boolean hasActiveTouches() {
        return !activePointerIds.isEmpty();
    }

    public boolean isPointerActive(int pointerId) {
        return activePointerIds.contains(pointerId);
    }
}
