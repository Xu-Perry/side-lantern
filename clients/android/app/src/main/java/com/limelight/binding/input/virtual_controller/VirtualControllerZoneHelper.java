package com.limelight.binding.input.virtual_controller;

import java.util.ArrayList;
import java.util.List;

/**
 * Pure-Java hit-testing for virtual controller elements and button-cluster deadzone hulls
 * (ABXY diamond, D-Pad, triggers/bumpers, and analog sticks).
 */
public final class VirtualControllerZoneHelper {
    private static final int[] CLUSTER_ABXY = new int[]{
            VirtualControllerElement.EID_A,
            VirtualControllerElement.EID_B,
            VirtualControllerElement.EID_X,
            VirtualControllerElement.EID_Y
    };

    private static final int[] CLUSTER_LEFT_TRIGGERS = new int[]{
            VirtualControllerElement.EID_LT,
            VirtualControllerElement.EID_LB
    };

    private static final int[] CLUSTER_RIGHT_TRIGGERS = new int[]{
            VirtualControllerElement.EID_RB,
            VirtualControllerElement.EID_RT
    };

    private static final int[][] BUTTON_CLUSTERS = new int[][]{
            CLUSTER_ABXY,
            CLUSTER_LEFT_TRIGGERS,
            CLUSTER_RIGHT_TRIGGERS
    };

    private static final float MAX_CLUSTER_GAP_FACTOR = 2.0f;

    private VirtualControllerZoneHelper() {}

    public static final class ElementBounds {
        public final int elementId;
        public final float left;
        public final float top;
        public final float right;
        public final float bottom;

        public ElementBounds(int elementId, float left, float top, float right, float bottom) {
            this.elementId = elementId;
            this.left = left;
            this.top = top;
            this.right = right;
            this.bottom = bottom;
        }

        public float width() {
            return Math.max(0f, right - left);
        }

        public float height() {
            return Math.max(0f, bottom - top);
        }

        public boolean isValid() {
            return right > left && bottom > top;
        }
    }

    /**
     * Returns true if (x, y) falls inside any visible element's expanded bounding rect
     * or inside a proximate button-cluster deadzone hull (e.g. center/notches of the ABXY
     * diamond or gap between paired triggers/bumpers).
     */
    public static boolean isPointInControlOrDeadzone(
            float x,
            float y,
            float paddingPx,
            List<ElementBounds> elements) {
        if (elements == null || elements.isEmpty()) {
            return false;
        }
        float pad = Math.max(0f, paddingPx);

        // 1. Check every individual element's expanded bounds (covers D-Pad, analog sticks,
        //    individual face buttons, triggers, start/back/guide, and config button).
        for (int i = 0; i < elements.size(); i++) {
            ElementBounds b = elements.get(i);
            if (b != null && b.isValid() && containsExpanded(b.left, b.top, b.right, b.bottom, pad, x, y)) {
                return true;
            }
        }

        // 2. Check button-cluster deadzone hulls for proximate cluster members.
        for (int[] clusterIds : BUTTON_CLUSTERS) {
            if (isPointInClusterHull(x, y, pad, elements, clusterIds)) {
                return true;
            }
        }

        return false;
    }

    private static boolean isPointInClusterHull(
            float x,
            float y,
            float pad,
            List<ElementBounds> elements,
            int[] clusterIds) {
        List<ElementBounds> members = new ArrayList<>(clusterIds.length);
        float maxDim = 0f;
        for (int i = 0; i < elements.size(); i++) {
            ElementBounds b = elements.get(i);
            if (b != null && b.isValid() && containsId(clusterIds, b.elementId)) {
                members.add(b);
                maxDim = Math.max(maxDim, Math.max(b.width(), b.height()));
            }
        }
        int n = members.size();
        if (n < 2) {
            return false;
        }

        // Group cluster members into connected components within a reasonable proximity gap so
        // customized layouts with widely separated buttons do not block the open center screen.
        float maxGap = maxDim * MAX_CLUSTER_GAP_FACTOR + pad * 2.0f;
        boolean[] visited = new boolean[n];
        int[] queue = new int[n];

        for (int start = 0; start < n; start++) {
            if (visited[start]) {
                continue;
            }
            int head = 0;
            int tail = 0;
            visited[start] = true;
            queue[tail++] = start;

            ElementBounds first = members.get(start);
            float minLeft = first.left;
            float minTop = first.top;
            float maxRight = first.right;
            float maxBottom = first.bottom;
            int count = 0;

            while (head < tail) {
                int curIdx = queue[head++];
                ElementBounds cur = members.get(curIdx);
                count++;
                minLeft = Math.min(minLeft, cur.left);
                minTop = Math.min(minTop, cur.top);
                maxRight = Math.max(maxRight, cur.right);
                maxBottom = Math.max(maxBottom, cur.bottom);

                for (int next = 0; next < n; next++) {
                    if (!visited[next] && rectGap(cur, members.get(next)) <= maxGap) {
                        visited[next] = true;
                        queue[tail++] = next;
                    }
                }
            }

            if (count >= 2 && containsExpanded(minLeft, minTop, maxRight, maxBottom, pad, x, y)) {
                return true;
            }
        }
        return false;
    }

    private static float rectGap(ElementBounds a, ElementBounds b) {
        float dx = Math.max(0f, Math.max(a.left - b.right, b.left - a.right));
        float dy = Math.max(0f, Math.max(a.top - b.bottom, b.top - a.bottom));
        return Math.max(dx, dy);
    }

    private static boolean containsId(int[] ids, int target) {
        for (int id : ids) {
            if (id == target) {
                return true;
            }
        }
        return false;
    }

    private static boolean containsExpanded(
            float left, float top, float right, float bottom,
            float pad, float x, float y) {
        return x >= (left - pad) && x <= (right + pad)
                && y >= (top - pad) && y <= (bottom + pad);
    }
}
