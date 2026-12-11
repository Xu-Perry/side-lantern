/**
 * Created by Karim Mreisi.
 */

package com.limelight.binding.input.virtual_controller;

import android.content.Context;
import android.content.res.Configuration;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.util.DisplayMetrics;
import android.view.DisplayCutout;
import android.view.View;
import android.view.WindowInsets;
import android.widget.FrameLayout;

import com.limelight.LimeLog;
import com.limelight.binding.input.ControllerHandler;

import java.util.ArrayList;
import java.util.List;

public class VirtualController {
    public static class ControllerInputContext {
        public short inputMap = 0x0000;
        public byte leftTrigger = 0x00;
        public byte rightTrigger = 0x00;
        public short rightStickX = 0x0000;
        public short rightStickY = 0x0000;
        public short leftStickX = 0x0000;
        public short leftStickY = 0x0000;
    }

    public enum ControllerMode {
        Active,
        EditLayout,
        MoveButtons,
        ResizeButtons
    }

    private static final boolean _PRINT_DEBUG_INFORMATION = false;
    private static final float SAFE_EDGE_MARGIN_DP = 6f;

    private final ControllerHandler controllerHandler;
    private final Context context;
    private final Handler handler;

    private final Runnable delayedRetransmitRunnable = new Runnable() {
        @Override
        public void run() {
            sendControllerInputContextInternal();
        }
    };

    private FrameLayout frame_layout = null;

    ControllerMode currentMode = ControllerMode.Active;
    ControllerInputContext inputContext = new ControllerInputContext();

    private final List<VirtualControllerElement> elements = new ArrayList<>();
    private final VirtualControllerTouchTracker touchTracker = new VirtualControllerTouchTracker();
    private boolean visible = false;

    private VirtualGamepadLayoutDocument activeLayout;
    private VirtualGamepadLayoutDocument draftLayout;
    private String editorSelectedKey;
    private VirtualGamepadLayoutStore.SafeArea lastAppliedSafeArea;

    public VirtualController(final ControllerHandler controllerHandler, FrameLayout layout, final Context context) {
        this.controllerHandler = controllerHandler;
        this.frame_layout = layout;
        this.context = context;
        this.handler = new Handler(Looper.getMainLooper());
    }

    Handler getHandler() {
        return handler;
    }

    public void hide() {
        visible = false;
        resetActiveTouches();
        for (VirtualControllerElement element : elements) {
            element.setVisibility(element.isLayoutVisible() ? View.INVISIBLE : View.GONE);
        }
    }

    public void show() {
        visible = true;
        for (VirtualControllerElement element : elements) {
            element.setVisibility(element.isLayoutVisible() ? View.VISIBLE : View.GONE);
        }
    }

    public boolean isVisible() {
        return visible;
    }

    public FrameLayout getLayout() {
        return frame_layout;
    }

    public boolean isEditingLayout() {
        return currentMode == ControllerMode.EditLayout;
    }

    public boolean isActiveAndVisible() {
        return visible && currentMode == ControllerMode.Active && !elements.isEmpty();
    }

    public void removeElements() {
        resetActiveTouches();
        for (VirtualControllerElement element : elements) {
            frame_layout.removeView(element);
        }
        elements.clear();
    }

    void onElementPointerDown(VirtualControllerElement element, int pointerId) {
        touchTracker.onPointerDown(element, pointerId);
    }

    void onElementPointerUp(VirtualControllerElement element, int pointerId) {
        touchTracker.onPointerUp(element, pointerId);
    }

    void onElementTouchEnded(VirtualControllerElement element) {
        touchTracker.onOwnerTouchEnded(element);
    }

    public void resetActiveTouches() {
        touchTracker.reset();
    }

    public int getActiveTouchCount() {
        return touchTracker.getActiveTouchCount();
    }

    public boolean hasActiveTouches() {
        return touchTracker.hasActiveTouches();
    }

    public boolean isPointInControlOrDeadzone(float x, float y, float paddingPx) {
        if (!isActiveAndVisible()) {
            return false;
        }
        List<VirtualControllerZoneHelper.ElementBounds> boundsList = new ArrayList<>(elements.size());
        for (VirtualControllerElement element : elements) {
            if (element == null || !element.isLayoutVisible() || element.getVisibility() != View.VISIBLE) {
                continue;
            }
            VirtualControllerZoneHelper.ElementBounds b = extractBounds(element.elementId, element);
            if (b != null) {
                boundsList.add(b);
            }
        }
        return VirtualControllerZoneHelper.isPointInControlOrDeadzone(x, y, paddingPx, boundsList);
    }

    private static VirtualControllerZoneHelper.ElementBounds extractBounds(int elementId, View view) {
        int width = view.getWidth();
        int height = view.getHeight();
        if (width > 0 && height > 0) {
            float left = view.getX();
            float top = view.getY();
            return new VirtualControllerZoneHelper.ElementBounds(
                    elementId, left, top, left + width, top + height);
        }
        if (view.getLayoutParams() instanceof FrameLayout.LayoutParams) {
            FrameLayout.LayoutParams lp = (FrameLayout.LayoutParams) view.getLayoutParams();
            if (lp.width > 0 && lp.height > 0) {
                return new VirtualControllerZoneHelper.ElementBounds(
                        elementId,
                        lp.leftMargin,
                        lp.topMargin,
                        lp.leftMargin + lp.width,
                        lp.topMargin + lp.height);
            }
        }
        return null;
    }

    public void setOpacity(int opacity) {
        for (VirtualControllerElement element : elements) {
            element.setOpacity(opacity);
        }
    }

    public void addElement(VirtualControllerElement element, int x, int y, int width, int height) {
        elements.add(element);
        FrameLayout.LayoutParams layoutParams = new FrameLayout.LayoutParams(width, height);
        layoutParams.setMargins(x, y, 0, 0);

        frame_layout.addView(element, layoutParams);
    }

    public List<VirtualControllerElement> getElements() {
        return elements;
    }

    public VirtualControllerElement getElementByKey(String key) {
        if (key == null) {
            return null;
        }
        for (VirtualControllerElement element : elements) {
            if (key.equals(element.getElementKey())) {
                return element;
            }
        }
        return null;
    }

    public VirtualGamepadLayoutDocument getActiveLayoutDocument() {
        return activeLayout;
    }

    public VirtualGamepadLayoutStore.SafeArea computeSafeArea() {
        DisplayMetrics dm = context.getResources().getDisplayMetrics();
        int containerW = frame_layout != null ? frame_layout.getWidth() : 0;
        int containerH = frame_layout != null ? frame_layout.getHeight() : 0;
        if (containerW <= 0 || containerH <= 0) {
            containerW = dm.widthPixels;
            containerH = dm.heightPixels;
        } else {
            // During onConfigurationChanged, the view bounds may still reflect the previous
            // orientation for one frame; reconcile with Configuration orientation if mismatched.
            int orientation = context.getResources().getConfiguration().orientation;
            if (orientation == Configuration.ORIENTATION_PORTRAIT && containerW > containerH) {
                if (dm.heightPixels > dm.widthPixels) {
                    containerW = dm.widthPixels;
                    containerH = dm.heightPixels;
                } else {
                    int tmp = containerW;
                    containerW = containerH;
                    containerH = tmp;
                }
            } else if (orientation == Configuration.ORIENTATION_LANDSCAPE && containerH > containerW) {
                if (dm.widthPixels > dm.heightPixels) {
                    containerW = dm.widthPixels;
                    containerH = dm.heightPixels;
                } else {
                    int tmp = containerW;
                    containerW = containerH;
                    containerH = tmp;
                }
            }
        }

        int edgePad = Math.max(4, Math.round(SAFE_EDGE_MARGIN_DP * dm.density));
        int insetLeft = edgePad;
        int insetTop = edgePad;
        int insetRight = edgePad;
        int insetBottom = edgePad;

        if (frame_layout != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            WindowInsets insets = frame_layout.getRootWindowInsets();
            if (insets != null) {
                DisplayCutout cutout = insets.getDisplayCutout();
                if (cutout != null) {
                    insetLeft = Math.max(insetLeft, cutout.getSafeInsetLeft());
                    insetTop = Math.max(insetTop, cutout.getSafeInsetTop());
                    insetRight = Math.max(insetRight, cutout.getSafeInsetRight());
                    insetBottom = Math.max(insetBottom, cutout.getSafeInsetBottom());
                }
            }
        }

        // Guard against pathological insets exceeding container dimensions
        if (insetLeft + insetRight >= containerW - 48) {
            insetLeft = edgePad;
            insetRight = edgePad;
        }
        if (insetTop + insetBottom >= containerH - 48) {
            insetTop = edgePad;
            insetBottom = edgePad;
        }

        return new VirtualGamepadLayoutStore.SafeArea(
                insetLeft,
                insetTop,
                Math.max(insetLeft + 1, containerW - insetRight),
                Math.max(insetTop + 1, containerH - insetBottom));
    }

    public boolean isPortraitOrientation() {
        return computeSafeArea().isPortrait();
    }

    private static final void _DBG(String text) {
        if (_PRINT_DEBUG_INFORMATION) {
            LimeLog.info("VirtualController: " + text);
        }
    }

    public void refreshLayout() {
        removeElements();

        List<VirtualControllerElement> created = VirtualControllerConfigurationLoader.createAllElements(this, context);
        for (VirtualControllerElement element : created) {
            addElement(element, 0, 0, 1, 1);
        }

        if (!isEditingLayout() || activeLayout == null) {
            activeLayout = VirtualGamepadLayoutStore.load(context);
        }

        VirtualGamepadLayoutDocument docToApply = (isEditingLayout() && draftLayout != null)
                ? draftLayout
                : activeLayout;
        applyLayoutDocumentInternal(docToApply);
    }

    public void onContainerSizeChanged() {
        if (elements.isEmpty()) {
            return;
        }
        VirtualGamepadLayoutStore.SafeArea currentSafe = computeSafeArea();
        if (lastAppliedSafeArea != null
                && lastAppliedSafeArea.left == currentSafe.left
                && lastAppliedSafeArea.top == currentSafe.top
                && lastAppliedSafeArea.right == currentSafe.right
                && lastAppliedSafeArea.bottom == currentSafe.bottom) {
            return;
        }
        VirtualGamepadLayoutDocument docToApply = (isEditingLayout() && draftLayout != null)
                ? draftLayout
                : activeLayout;
        if (docToApply == null) {
            activeLayout = VirtualGamepadLayoutStore.load(context);
            docToApply = activeLayout;
        }
        applyLayoutDocumentInternal(docToApply);
    }

    public void applyLayoutDocument(VirtualGamepadLayoutDocument doc) {
        if (doc == null) {
            return;
        }
        activeLayout = doc;
        if (elements.isEmpty()) {
            refreshLayout();
            return;
        }
        applyLayoutDocumentInternal(doc);
    }

    public VirtualGamepadLayoutDocument beginLayoutEdit() {
        if (elements.isEmpty()) {
            refreshLayout();
        }
        if (activeLayout == null) {
            activeLayout = VirtualGamepadLayoutStore.load(context);
        }
        resetActiveTouches();
        clearInputContext();
        currentMode = ControllerMode.EditLayout;
        draftLayout = activeLayout.copy();
        editorSelectedKey = null;
        applyLayoutDocumentInternal(draftLayout);
        return draftLayout;
    }

    public void applyPreviewLayout(VirtualGamepadLayoutDocument previewDoc, String selectedKey) {
        if (previewDoc == null) {
            return;
        }
        this.draftLayout = previewDoc;
        this.editorSelectedKey = selectedKey;
        if (!elements.isEmpty()) {
            applyLayoutDocumentInternal(previewDoc);
        }
    }

    public void commitLayoutEdit(VirtualGamepadLayoutDocument finalDoc) {
        if (finalDoc != null) {
            VirtualGamepadLayoutStore.save(context, finalDoc);
            this.activeLayout = finalDoc.copy();
        }
        this.draftLayout = null;
        this.editorSelectedKey = null;
        this.currentMode = ControllerMode.Active;
        if (activeLayout != null && !elements.isEmpty()) {
            applyLayoutDocumentInternal(activeLayout);
        }
    }

    public void cancelLayoutEdit() {
        this.draftLayout = null;
        this.editorSelectedKey = null;
        this.currentMode = ControllerMode.Active;
        if (activeLayout != null && !elements.isEmpty()) {
            applyLayoutDocumentInternal(activeLayout);
        }
    }

    private void applyLayoutDocumentInternal(VirtualGamepadLayoutDocument doc) {
        if (doc == null || elements.isEmpty()) {
            return;
        }
        VirtualGamepadLayoutStore.SafeArea safeArea = computeSafeArea();
        lastAppliedSafeArea = safeArea;
        VirtualGamepadLayoutProfile profile = doc.getProfile(safeArea.isPortrait());
        boolean editing = isEditingLayout();

        for (VirtualControllerElement element : elements) {
            String key = element.getElementKey();
            VirtualGamepadLayoutStore.ElementSpec spec = VirtualGamepadLayoutStore.getSpec(key);
            if (spec == null) {
                continue;
            }
            VirtualGamepadElementLayout elemLayout = profile.get(key);
            if (elemLayout == null) {
                elemLayout = new VirtualGamepadElementLayout(0.5f, 0.5f, 1.0f, null, false);
            }

            VirtualGamepadLayoutStore.PixelRect rect = VirtualGamepadLayoutStore.resolveElementBounds(
                    safeArea, spec, elemLayout);

            FrameLayout.LayoutParams lp = (FrameLayout.LayoutParams) element.getLayoutParams();
            if (lp == null) {
                lp = new FrameLayout.LayoutParams(rect.width, rect.height);
            } else {
                lp.width = rect.width;
                lp.height = rect.height;
            }
            lp.leftMargin = rect.left;
            lp.topMargin = rect.top;
            lp.rightMargin = 0;
            lp.bottomMargin = 0;
            element.setLayoutParams(lp);

            element.setLayoutScale(elemLayout.scale);
            element.setCustomOpacity(elemLayout.opacity);
            element.setLayoutVisible(elemLayout.visible);
            element.setEffectiveOpacity(elemLayout.effectiveOpacity(doc.globalOpacity));
            element.setEditorState(editing, editing && key.equals(editorSelectedKey));

            if (!elemLayout.visible) {
                element.setVisibility(View.GONE);
            } else if (visible || editing) {
                element.setVisibility(View.VISIBLE);
            } else {
                element.setVisibility(View.INVISIBLE);
            }
        }
    }

    private void clearInputContext() {
        boolean hadInput = inputContext.inputMap != 0
                || inputContext.leftTrigger != 0
                || inputContext.rightTrigger != 0
                || inputContext.leftStickX != 0
                || inputContext.leftStickY != 0
                || inputContext.rightStickX != 0
                || inputContext.rightStickY != 0;
        inputContext.inputMap = 0;
        inputContext.leftTrigger = 0;
        inputContext.rightTrigger = 0;
        inputContext.leftStickX = 0;
        inputContext.leftStickY = 0;
        inputContext.rightStickX = 0;
        inputContext.rightStickY = 0;
        if (hadInput) {
            sendControllerInputContext();
        }
    }

    public ControllerMode getControllerMode() {
        return currentMode;
    }

    public ControllerInputContext getControllerInputContext() {
        return inputContext;
    }

    private void sendControllerInputContextInternal() {
        _DBG("INPUT_MAP + " + inputContext.inputMap);
        _DBG("LEFT_TRIGGER " + inputContext.leftTrigger);
        _DBG("RIGHT_TRIGGER " + inputContext.rightTrigger);
        _DBG("LEFT STICK X: " + inputContext.leftStickX + " Y: " + inputContext.leftStickY);
        _DBG("RIGHT STICK X: " + inputContext.rightStickX + " Y: " + inputContext.rightStickY);

        if (controllerHandler != null) {
            controllerHandler.reportOscState(
                    inputContext.inputMap,
                    inputContext.leftStickX,
                    inputContext.leftStickY,
                    inputContext.rightStickX,
                    inputContext.rightStickY,
                    inputContext.leftTrigger,
                    inputContext.rightTrigger
            );
        }
    }

    void sendControllerInputContext() {
        // Cancel retransmissions of prior gamepad inputs
        handler.removeCallbacks(delayedRetransmitRunnable);

        sendControllerInputContextInternal();

        // HACK: GFE sometimes discards gamepad packets when they are received
        // very shortly after another. This can be critical if an axis zeroing packet
        // is lost and causes an analog stick to get stuck. To avoid this, we retransmit
        // the gamepad state a few times unless another input event happens before then.
        handler.postDelayed(delayedRetransmitRunnable, 25);
        handler.postDelayed(delayedRetransmitRunnable, 50);
        handler.postDelayed(delayedRetransmitRunnable, 75);
    }
}
