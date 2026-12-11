package com.limelight.ui;

import android.content.Context;
import android.content.res.ColorStateList;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.DashPathEffect;
import android.graphics.Paint;
import android.graphics.RectF;
import android.graphics.Typeface;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewConfiguration;
import android.view.ViewGroup;
import android.widget.FrameLayout;
import android.widget.HorizontalScrollView;
import android.widget.LinearLayout;
import android.widget.SeekBar;
import android.widget.TextView;
import android.widget.Toast;

import com.limelight.R;
import com.limelight.binding.input.virtual_controller.VirtualController;
import com.limelight.binding.input.virtual_controller.VirtualGamepadElementLayout;
import com.limelight.binding.input.virtual_controller.VirtualGamepadLayoutDocument;
import com.limelight.binding.input.virtual_controller.VirtualGamepadLayoutProfile;
import com.limelight.binding.input.virtual_controller.VirtualGamepadLayoutStore;
import com.limelight.preferences.PreferenceConfiguration;

import java.util.Locale;

/**
 * In-stream interactive layout editor for the virtual gamepad:
 * - Suspends stream touch & zoom while open
 * - Renders alignment grid, safe-area frame, and live selection/drag crosshairs
 * - Supports drag-to-reposition (safe-area clamped), tap-to-select, per-element scale (0.6x-1.8x),
 *   global/selected opacity (15%-100%) with inherit reset, hide/restore chips, presets,
 *   auto-switching Landscape/Portrait profile indicator, collapse/expand & top/bottom dock toggles,
 *   Reset, Cancel, and Save.
 */
public class VirtualControllerEditorOverlay extends FrameLayout {
    public interface Callbacks {
        void onClosed(boolean saved);
    }

    private static final int SCALE_STEPS = 24; // 0.60 .. 1.80 in 0.05 increments
    private static final int OPACITY_MIN_PERCENT = 15;
    private static final int OPACITY_MAX_PERCENT = 100;

    private Callbacks callbacks;
    private VirtualController virtualController;
    private VirtualGamepadLayoutDocument draftDoc;
    private String selectedKey = null;
    private boolean opacityScopeSelected = false;
    private boolean dockedBottom = false;
    private boolean inspectorCollapsed = false;
    private boolean updatingSeekBars = false;

    // Touch / drag state
    private final float touchSlopPx;
    private int activePointerId = MotionEvent.INVALID_POINTER_ID;
    private String dragKey = null;
    private float downX;
    private float downY;
    private float dragOffsetX;
    private float dragOffsetY;
    private boolean dragging = false;

    // Paints for grid, safe-area frame, element outlines, and selection label
    private final Paint gridPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint centerAxisPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint safeFramePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint elementOutlinePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint selectedFillPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint selectedStrokePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint dragGuidePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint badgeBgPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint badgeTextPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final RectF scratchRect = new RectF();

    // Floating inspector views
    private final LinearLayout inspectorCard;
    private final LinearLayout inspectorBody;
    private final TextView profileBadgeView;
    private final TextView collapseToggleBtn;
    private final TextView dockToggleBtn;
    private final LinearLayout presetRow;
    private final TextView tapHintView;
    private final LinearLayout selectedSection;
    private final TextView selectedNameView;
    private final TextView scaleValueView;
    private final SeekBar scaleSeekBar;
    private final TextView opacityScopeGlobalChip;
    private final TextView opacityScopeSelectedChip;
    private final TextView opacityInheritChip;
    private final TextView opacityValueView;
    private final SeekBar opacitySeekBar;
    private final LinearLayout hiddenContainer;
    private final LinearLayout hiddenChipsRow;

    public VirtualControllerEditorOverlay(Context context) {
        super(context);
        setVisibility(GONE);
        setWillNotDraw(false);
        touchSlopPx = ViewConfiguration.get(context).getScaledTouchSlop();

        initPaints(context);

        inspectorCard = new LinearLayout(context);
        inspectorCard.setOrientation(LinearLayout.VERTICAL);
        inspectorCard.setClickable(true);
        inspectorCard.setPadding(dp(10), dp(8), dp(10), dp(8));
        inspectorCard.setBackground(SideLanternTheme.roundedRectBordered(
                SideLanternTheme.withAlpha(SideLanternTheme.background(context), 0xEE),
                SideLanternTheme.divider(context),
                dp(1),
                dp(14)));

        // Row 1: Scroll-safe header row (Profile badge + collapse + dock flip + Reset / Cancel / Save)
        HorizontalScrollView headerScroll = new HorizontalScrollView(context);
        headerScroll.setHorizontalScrollBarEnabled(false);
        headerScroll.setFillViewport(true);

        LinearLayout headerRow = new LinearLayout(context);
        headerRow.setOrientation(LinearLayout.HORIZONTAL);
        headerRow.setGravity(Gravity.CENTER_VERTICAL);

        profileBadgeView = new TextView(context);
        profileBadgeView.setTextSize(11);
        profileBadgeView.setTypeface(null, Typeface.BOLD);
        profileBadgeView.setSingleLine(true);
        profileBadgeView.setPadding(dp(7), dp(4), dp(7), dp(4));
        int gold = SideLanternTheme.accentGold(context);
        profileBadgeView.setTextColor(gold);
        profileBadgeView.setBackground(SideLanternTheme.roundedRect(
                SideLanternTheme.withAlpha(gold, 0x26), dp(8)));
        headerRow.addView(profileBadgeView);

        View spacer = new View(context);
        headerRow.addView(spacer, new LinearLayout.LayoutParams(dp(4), 1, 1f));

        collapseToggleBtn = makeCompactButton("▴", SideLanternTheme.textSecondary(context),
                SideLanternTheme.surface(context));
        collapseToggleBtn.setOnClickListener(v -> {
            inspectorCollapsed = !inspectorCollapsed;
            updateCollapseState();
        });
        addWithLeftMargin(headerRow, collapseToggleBtn, dp(4));

        dockToggleBtn = makeCompactButton("⇅", SideLanternTheme.textSecondary(context),
                SideLanternTheme.surface(context));
        dockToggleBtn.setOnClickListener(v -> {
            dockedBottom = !dockedBottom;
            updateInspectorPosition();
        });
        addWithLeftMargin(headerRow, dockToggleBtn, dp(4));

        TextView resetBtn = makeCompactButton(
                context.getString(R.string.sl_osc_editor_reset),
                SideLanternTheme.textPrimary(context),
                SideLanternTheme.surface(context));
        resetBtn.setOnClickListener(v -> resetCurrentProfile());
        addWithLeftMargin(headerRow, resetBtn, dp(4));

        TextView cancelBtn = makeCompactButton(
                context.getString(R.string.sl_cancel),
                SideLanternTheme.textPrimary(context),
                SideLanternTheme.surface(context));
        cancelBtn.setOnClickListener(v -> cancelAndClose());
        addWithLeftMargin(headerRow, cancelBtn, dp(4));

        int onAccent = SideLanternTheme.isDarkMode(context) ? 0xFF0E1210 : Color.WHITE;
        TextView saveBtn = makeCompactButton(
                context.getString(R.string.sl_osc_editor_save),
                onAccent,
                SideLanternTheme.accent(context));
        saveBtn.setTypeface(null, Typeface.BOLD);
        saveBtn.setOnClickListener(v -> saveAndClose());
        addWithLeftMargin(headerRow, saveBtn, dp(4));

        headerScroll.addView(headerRow, new ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        inspectorCard.addView(headerScroll, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        // Collapsible inspector body
        inspectorBody = new LinearLayout(context);
        inspectorBody.setOrientation(LinearLayout.VERTICAL);
        inspectorCard.addView(inspectorBody, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        // Row 2: Presets (horizontally scrollable)
        HorizontalScrollView presetScroll = new HorizontalScrollView(context);
        presetScroll.setHorizontalScrollBarEnabled(false);
        presetRow = new LinearLayout(context);
        presetRow.setOrientation(LinearLayout.HORIZONTAL);
        presetScroll.addView(presetRow);
        LinearLayout.LayoutParams presetLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        presetLp.topMargin = dp(6);
        inspectorBody.addView(presetScroll, presetLp);

        // Row 3a: Hint when no control selected
        tapHintView = new TextView(context);
        tapHintView.setText(R.string.sl_osc_editor_tap_hint);
        tapHintView.setTextColor(SideLanternTheme.textSecondary(context));
        tapHintView.setTextSize(11);
        tapHintView.setGravity(Gravity.CENTER_HORIZONTAL);
        LinearLayout.LayoutParams hintLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        hintLp.topMargin = dp(6);
        inspectorBody.addView(tapHintView, hintLp);

        // Row 3b: Selected control section (header row + full-width Scale SeekBar)
        selectedSection = new LinearLayout(context);
        selectedSection.setOrientation(LinearLayout.VERTICAL);
        selectedSection.setVisibility(GONE);

        LinearLayout selectedHeaderRow = new LinearLayout(context);
        selectedHeaderRow.setOrientation(LinearLayout.HORIZONTAL);
        selectedHeaderRow.setGravity(Gravity.CENTER_VERTICAL);

        selectedNameView = new TextView(context);
        selectedNameView.setTextSize(12);
        selectedNameView.setTypeface(null, Typeface.BOLD);
        selectedNameView.setTextColor(SideLanternTheme.accent(context));
        selectedNameView.setSingleLine(true);
        selectedHeaderRow.addView(selectedNameView);

        TextView sizeLabel = new TextView(context);
        sizeLabel.setText(R.string.sl_osc_editor_size);
        sizeLabel.setTextSize(11);
        sizeLabel.setTextColor(SideLanternTheme.textSecondary(context));
        addWithLeftMargin(selectedHeaderRow, sizeLabel, dp(8));

        scaleValueView = new TextView(context);
        scaleValueView.setTextSize(11);
        scaleValueView.setTextColor(SideLanternTheme.textPrimary(context));
        scaleValueView.setSingleLine(true);
        addWithLeftMargin(selectedHeaderRow, scaleValueView, dp(4));

        View selSpacer = new View(context);
        selectedHeaderRow.addView(selSpacer, new LinearLayout.LayoutParams(0, 1, 1f));

        int danger = SideLanternTheme.dangerRed(context);
        TextView hideBtn = makeCompactButton(
                context.getString(R.string.sl_osc_editor_hide),
                danger,
                SideLanternTheme.withAlpha(danger, 0x24));
        hideBtn.setOnClickListener(v -> hideSelectedControl());
        addWithLeftMargin(selectedHeaderRow, hideBtn, dp(6));

        selectedSection.addView(selectedHeaderRow, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        scaleSeekBar = new SeekBar(context);
        scaleSeekBar.setMax(SCALE_STEPS);
        tintSeekBar(scaleSeekBar, context);
        scaleSeekBar.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
            @Override
            public void onProgressChanged(SeekBar seekBar, int progress, boolean fromUser) {
                if (updatingSeekBars || !fromUser || selectedKey == null) {
                    return;
                }
                float scale = VirtualGamepadElementLayout.MIN_SCALE + progress * 0.05f;
                applySelectedScale(scale);
            }

            @Override
            public void onStartTrackingTouch(SeekBar seekBar) {}

            @Override
            public void onStopTrackingTouch(SeekBar seekBar) {}
        });
        LinearLayout.LayoutParams scaleSeekLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        scaleSeekLp.topMargin = dp(2);
        selectedSection.addView(scaleSeekBar, scaleSeekLp);

        LinearLayout.LayoutParams selSecLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        selSecLp.topMargin = dp(6);
        inspectorBody.addView(selectedSection, selSecLp);

        // Row 4: Opacity section (Scope chips header row + full-width Opacity SeekBar)
        LinearLayout opacitySection = new LinearLayout(context);
        opacitySection.setOrientation(LinearLayout.VERTICAL);

        LinearLayout opacityHeaderRow = new LinearLayout(context);
        opacityHeaderRow.setOrientation(LinearLayout.HORIZONTAL);
        opacityHeaderRow.setGravity(Gravity.CENTER_VERTICAL);

        TextView opacityLabel = new TextView(context);
        opacityLabel.setText(R.string.sl_osc_editor_opacity);
        opacityLabel.setTextSize(11);
        opacityLabel.setTextColor(SideLanternTheme.textSecondary(context));
        opacityHeaderRow.addView(opacityLabel);

        opacityScopeGlobalChip = makeMiniChip(context.getString(R.string.sl_osc_editor_scope_global));
        opacityScopeGlobalChip.setOnClickListener(v -> {
            opacityScopeSelected = false;
            refreshInspectorUi();
        });
        addWithLeftMargin(opacityHeaderRow, opacityScopeGlobalChip, dp(6));

        opacityScopeSelectedChip = makeMiniChip(context.getString(R.string.sl_osc_editor_scope_selected));
        opacityScopeSelectedChip.setOnClickListener(v -> {
            if (selectedKey != null) {
                opacityScopeSelected = true;
                refreshInspectorUi();
            }
        });
        addWithLeftMargin(opacityHeaderRow, opacityScopeSelectedChip, dp(4));

        opacityInheritChip = makeMiniChip(context.getString(R.string.sl_osc_editor_inherit));
        opacityInheritChip.setOnClickListener(v -> clearSelectedOpacityOverride());
        opacityInheritChip.setVisibility(GONE);
        addWithLeftMargin(opacityHeaderRow, opacityInheritChip, dp(4));

        View opSpacer = new View(context);
        opacityHeaderRow.addView(opSpacer, new LinearLayout.LayoutParams(dp(4), 1, 1f));

        opacityValueView = new TextView(context);
        opacityValueView.setTextSize(11);
        opacityValueView.setTextColor(SideLanternTheme.textPrimary(context));
        opacityValueView.setSingleLine(true);
        addWithLeftMargin(opacityHeaderRow, opacityValueView, dp(4));

        opacitySection.addView(opacityHeaderRow, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        opacitySeekBar = new SeekBar(context);
        opacitySeekBar.setMax(OPACITY_MAX_PERCENT - OPACITY_MIN_PERCENT);
        tintSeekBar(opacitySeekBar, context);
        opacitySeekBar.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
            @Override
            public void onProgressChanged(SeekBar seekBar, int progress, boolean fromUser) {
                if (updatingSeekBars || !fromUser) {
                    return;
                }
                int percent = OPACITY_MIN_PERCENT + progress;
                applyOpacityChange(percent / 100.0f);
            }

            @Override
            public void onStartTrackingTouch(SeekBar seekBar) {}

            @Override
            public void onStopTrackingTouch(SeekBar seekBar) {}
        });
        LinearLayout.LayoutParams opSeekLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        opSeekLp.topMargin = dp(2);
        opacitySection.addView(opacitySeekBar, opSeekLp);

        LinearLayout.LayoutParams opSecLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        opSecLp.topMargin = dp(6);
        inspectorBody.addView(opacitySection, opSecLp);

        // Row 5: Hidden control restore chips
        hiddenContainer = new LinearLayout(context);
        hiddenContainer.setOrientation(LinearLayout.HORIZONTAL);
        hiddenContainer.setGravity(Gravity.CENTER_VERTICAL);
        hiddenContainer.setVisibility(GONE);

        TextView hiddenLabel = new TextView(context);
        hiddenLabel.setText(R.string.sl_osc_editor_hidden_label);
        hiddenLabel.setTextSize(11);
        hiddenLabel.setTextColor(SideLanternTheme.textSecondary(context));
        hiddenContainer.addView(hiddenLabel);

        HorizontalScrollView hiddenScroll = new HorizontalScrollView(context);
        hiddenScroll.setHorizontalScrollBarEnabled(false);
        hiddenChipsRow = new LinearLayout(context);
        hiddenChipsRow.setOrientation(LinearLayout.HORIZONTAL);
        hiddenScroll.addView(hiddenChipsRow);
        LinearLayout.LayoutParams hsLp = new LinearLayout.LayoutParams(
                0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f);
        hsLp.leftMargin = dp(6);
        hiddenContainer.addView(hiddenScroll, hsLp);

        LinearLayout.LayoutParams hidLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        hidLp.topMargin = dp(6);
        inspectorBody.addView(hiddenContainer, hidLp);

        FrameLayout.LayoutParams cardLp = new FrameLayout.LayoutParams(
                dp(380), ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP | Gravity.CENTER_HORIZONTAL);
        addView(inspectorCard, cardLp);
    }

    private void initPaints(Context context) {
        int accent = SideLanternTheme.accent(context);

        gridPaint.setColor(0x28FFFFFF);
        gridPaint.setStrokeWidth(Math.max(1f, dp(0.75f)));
        gridPaint.setStyle(Paint.Style.STROKE);

        centerAxisPaint.setColor(0x4CFFFFFF);
        centerAxisPaint.setStrokeWidth(Math.max(1f, dp(1f)));
        centerAxisPaint.setStyle(Paint.Style.STROKE);

        safeFramePaint.setColor(SideLanternTheme.withAlpha(accent, 0x99));
        safeFramePaint.setStrokeWidth(dp(1.5f));
        safeFramePaint.setStyle(Paint.Style.STROKE);
        safeFramePaint.setPathEffect(new DashPathEffect(new float[]{dp(6), dp(4)}, 0));

        elementOutlinePaint.setColor(0x44FFFFFF);
        elementOutlinePaint.setStrokeWidth(Math.max(1f, dp(1f)));
        elementOutlinePaint.setStyle(Paint.Style.STROKE);

        selectedFillPaint.setColor(SideLanternTheme.withAlpha(accent, 0x26));
        selectedFillPaint.setStyle(Paint.Style.FILL);

        selectedStrokePaint.setColor(accent);
        selectedStrokePaint.setStrokeWidth(dp(2.5f));
        selectedStrokePaint.setStyle(Paint.Style.STROKE);

        dragGuidePaint.setColor(SideLanternTheme.withAlpha(SideLanternTheme.accentGold(context), 0xCC));
        dragGuidePaint.setStrokeWidth(dp(1.25f));
        dragGuidePaint.setStyle(Paint.Style.STROKE);
        dragGuidePaint.setPathEffect(new DashPathEffect(new float[]{dp(4), dp(4)}, 0));

        badgeBgPaint.setColor(accent);
        badgeBgPaint.setStyle(Paint.Style.FILL);

        badgeTextPaint.setColor(SideLanternTheme.isDarkMode(context) ? 0xFF0E1210 : Color.WHITE);
        badgeTextPaint.setTextSize(dp(11));
        badgeTextPaint.setTypeface(Typeface.create(Typeface.DEFAULT, Typeface.BOLD));
        badgeTextPaint.setTextAlign(Paint.Align.CENTER);
    }

    public void setCallbacks(Callbacks callbacks) {
        this.callbacks = callbacks;
    }

    public boolean isOpen() {
        return getVisibility() == VISIBLE;
    }

    public void open(VirtualController controller) {
        if (controller == null) {
            return;
        }
        this.virtualController = controller;
        this.draftDoc = controller.beginLayoutEdit();
        this.selectedKey = null;
        this.opacityScopeSelected = false;
        this.dockedBottom = false;
        this.inspectorCollapsed = false;
        resetDragState();

        setVisibility(VISIBLE);
        bringToFront();
        updateCollapseState();
        updateInspectorPosition();
        refreshInspectorUi();
        invalidate();
    }

    public void onHostBoundsChanged() {
        if (!isOpen() || virtualController == null || draftDoc == null) {
            return;
        }
        resetDragState();
        virtualController.onContainerSizeChanged();
        VirtualGamepadLayoutProfile activeProfile = getActiveProfile();
        if (selectedKey != null) {
            VirtualGamepadElementLayout elem = activeProfile.get(selectedKey);
            if (elem == null || !elem.visible) {
                selectedKey = null;
                opacityScopeSelected = false;
            }
        }
        virtualController.applyPreviewLayout(draftDoc);
        updateInspectorPosition();
        refreshInspectorUi();
        invalidate();
    }

    public void saveAndClose() {
        if (!isOpen()) {
            return;
        }
        if (virtualController != null && draftDoc != null) {
            virtualController.commitLayoutEdit(draftDoc);
        }
        Toast.makeText(getContext(), R.string.sl_osc_editor_saved_toast, Toast.LENGTH_SHORT).show();
        closeInternal(true);
    }

    public void cancelAndClose() {
        if (!isOpen()) {
            return;
        }
        if (virtualController != null) {
            virtualController.cancelLayoutEdit();
        }
        closeInternal(false);
    }

    private void closeInternal(boolean saved) {
        setVisibility(GONE);
        draftDoc = null;
        selectedKey = null;
        resetDragState();
        if (callbacks != null) {
            callbacks.onClosed(saved);
        }
    }

    private void resetDragState() {
        dragging = false;
        dragKey = null;
        activePointerId = MotionEvent.INVALID_POINTER_ID;
    }

    private void updateCollapseState() {
        inspectorBody.setVisibility(inspectorCollapsed ? GONE : VISIBLE);
        collapseToggleBtn.setText(inspectorCollapsed ? "▾" : "▴");
    }

    private VirtualGamepadLayoutProfile getActiveProfile() {
        boolean portrait = virtualController != null && virtualController.isPortraitOrientation();
        return draftDoc.getProfile(portrait);
    }

    private void updateInspectorPosition() {
        if (virtualController == null) {
            return;
        }
        VirtualGamepadLayoutStore.SafeArea safe = virtualController.computeSafeArea();
        int maxWidth = Math.max(dp(260), Math.min(dp(420), Math.round(safe.width()) - dp(16)));
        int gravity = (dockedBottom ? Gravity.BOTTOM : Gravity.TOP) | Gravity.CENTER_HORIZONTAL;
        FrameLayout.LayoutParams lp = new FrameLayout.LayoutParams(
                maxWidth, ViewGroup.LayoutParams.WRAP_CONTENT, gravity);
        int edgeOffset = dp(8);
        if (dockedBottom) {
            int bottomInset = Math.max(edgeOffset, getHeight() > 0
                    ? Math.round(getHeight() - safe.bottom) + edgeOffset
                    : edgeOffset);
            lp.bottomMargin = bottomInset;
        } else {
            lp.topMargin = Math.round(safe.top) + edgeOffset;
        }
        inspectorCard.setLayoutParams(lp);
    }

    private void refreshInspectorUi() {
        if (draftDoc == null || virtualController == null) {
            return;
        }
        boolean portrait = virtualController.isPortraitOrientation();
        profileBadgeView.setText(portrait
                ? R.string.sl_osc_editor_profile_portrait
                : R.string.sl_osc_editor_profile_landscape);

        VirtualGamepadLayoutProfile profile = draftDoc.getProfile(portrait);
        rebuildPresetChips(profile.presetId);
        rebuildHiddenChips(profile);

        VirtualGamepadElementLayout selectedElem = selectedKey != null ? profile.get(selectedKey) : null;
        if (selectedElem == null || !selectedElem.visible) {
            selectedKey = null;
            opacityScopeSelected = false;
            selectedElem = null;
        }

        if (selectedElem != null) {
            tapHintView.setVisibility(GONE);
            selectedSection.setVisibility(VISIBLE);
            selectedNameView.setText(VirtualGamepadLayoutStore.displayNameForKey(selectedKey));
            updatingSeekBars = true;
            int scaleProgress = Math.round(
                    (selectedElem.scale - VirtualGamepadElementLayout.MIN_SCALE) / 0.05f);
            scaleSeekBar.setProgress(Math.max(0, Math.min(SCALE_STEPS, scaleProgress)));
            scaleValueView.setText(String.format(Locale.US, "%.2fx", selectedElem.scale));
            updatingSeekBars = false;
        } else {
            tapHintView.setVisibility(VISIBLE);
            selectedSection.setVisibility(GONE);
        }

        // Opacity scope & SeekBar
        boolean useSelectedScope = opacityScopeSelected && selectedElem != null;
        styleMiniChip(opacityScopeGlobalChip, !useSelectedScope, true);
        styleMiniChip(opacityScopeSelectedChip, useSelectedScope, selectedElem != null);

        float displayedOpacity = useSelectedScope
                ? selectedElem.effectiveOpacity(draftDoc.globalOpacity)
                : draftDoc.globalOpacity;
        int opPercent = VirtualGamepadLayoutStore.opacityToPercent(displayedOpacity);

        updatingSeekBars = true;
        opacitySeekBar.setProgress(Math.max(0, Math.min(
                OPACITY_MAX_PERCENT - OPACITY_MIN_PERCENT,
                opPercent - OPACITY_MIN_PERCENT)));
        opacityValueView.setText(opPercent + "%");
        updatingSeekBars = false;

        boolean hasOverride = useSelectedScope && selectedElem.opacity != null;
        opacityInheritChip.setVisibility(hasOverride ? VISIBLE : GONE);
        if (hasOverride) {
            styleMiniChip(opacityInheritChip, false, true);
        }
    }

    private void rebuildPresetChips(String activePreset) {
        presetRow.removeAllViews();
        String[][] presets = new String[][]{
                {VirtualGamepadLayoutStore.PRESET_DEFAULT, getContext().getString(R.string.sl_osc_editor_preset_default)},
                {VirtualGamepadLayoutStore.PRESET_COMPACT, getContext().getString(R.string.sl_osc_editor_preset_compact)},
                {VirtualGamepadLayoutStore.PRESET_FPS, getContext().getString(R.string.sl_osc_editor_preset_fps)},
                {VirtualGamepadLayoutStore.PRESET_MINIMAL, getContext().getString(R.string.sl_osc_editor_preset_minimal)}
        };
        for (int i = 0; i < presets.length; i++) {
            final String presetId = presets[i][0];
            boolean selected = presetId.equals(activePreset);
            TextView chip = makeMiniChip(presets[i][1]);
            styleMiniChip(chip, selected, true);
            chip.setOnClickListener(v -> applyPreset(presetId));
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            if (i > 0) {
                lp.leftMargin = dp(6);
            }
            presetRow.addView(chip, lp);
        }
    }

    private void rebuildHiddenChips(VirtualGamepadLayoutProfile profile) {
        hiddenChipsRow.removeAllViews();
        int hiddenCount = 0;
        for (VirtualGamepadLayoutStore.ElementSpec spec : VirtualGamepadLayoutStore.getAllSpecs()) {
            VirtualGamepadElementLayout elem = profile.get(spec.key);
            if (elem != null && !elem.visible) {
                TextView chip = makeMiniChip("+ " + spec.displayName);
                styleMiniChip(chip, false, true);
                final String key = spec.key;
                chip.setOnClickListener(v -> restoreHiddenControl(key));
                LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
                if (hiddenCount > 0) {
                    lp.leftMargin = dp(6);
                }
                hiddenChipsRow.addView(chip, lp);
                hiddenCount++;
            }
        }
        hiddenContainer.setVisibility(hiddenCount > 0 ? VISIBLE : GONE);
    }

    private void applyPreset(String presetId) {
        if (draftDoc == null || virtualController == null) {
            return;
        }
        boolean portrait = virtualController.isPortraitOrientation();
        PreferenceConfiguration config = PreferenceConfiguration.readPreferences(getContext());
        VirtualGamepadLayoutProfile newProfile = VirtualGamepadLayoutStore.createPresetProfile(
                presetId, portrait, config.showGuideButton);
        draftDoc.setProfile(portrait, newProfile);
        selectedKey = null;
        opacityScopeSelected = false;
        virtualController.applyPreviewLayout(draftDoc);
        refreshInspectorUi();
        invalidate();
    }

    private void resetCurrentProfile() {
        if (draftDoc == null || virtualController == null) {
            return;
        }
        PreferenceConfiguration config = PreferenceConfiguration.readPreferences(getContext());
        String defaultPreset = config.onlyL3R3
                ? VirtualGamepadLayoutStore.PRESET_MINIMAL
                : VirtualGamepadLayoutStore.PRESET_DEFAULT;
        applyPreset(defaultPreset);
    }

    private void applySelectedScale(float scale) {
        if (draftDoc == null || virtualController == null || selectedKey == null) {
            return;
        }
        VirtualGamepadLayoutProfile profile = getActiveProfile();
        VirtualGamepadElementLayout elem = profile.get(selectedKey);
        if (elem == null) {
            return;
        }
        elem.scale = VirtualGamepadElementLayout.clampScale(scale);
        profile.presetId = VirtualGamepadLayoutStore.PRESET_CUSTOM;
        scaleValueView.setText(String.format(Locale.US, "%.2fx", elem.scale));
        virtualController.applyPreviewLayout(draftDoc);
        rebuildPresetChips(profile.presetId);
        invalidate();
    }

    private void applyOpacityChange(float opacity) {
        if (draftDoc == null || virtualController == null) {
            return;
        }
        float clamped = VirtualGamepadElementLayout.clampOpacity(opacity);
        int percent = VirtualGamepadLayoutStore.opacityToPercent(clamped);
        opacityValueView.setText(percent + "%");

        VirtualGamepadLayoutProfile profile = getActiveProfile();
        if (opacityScopeSelected && selectedKey != null) {
            VirtualGamepadElementLayout elem = profile.get(selectedKey);
            if (elem != null) {
                elem.opacity = clamped;
                if (!VirtualGamepadLayoutStore.PRESET_CUSTOM.equals(profile.presetId)) {
                    profile.presetId = VirtualGamepadLayoutStore.PRESET_CUSTOM;
                    rebuildPresetChips(profile.presetId);
                }
                opacityInheritChip.setVisibility(VISIBLE);
                styleMiniChip(opacityInheritChip, false, true);
            }
        } else {
            draftDoc.globalOpacity = clamped;
        }
        virtualController.applyPreviewLayout(draftDoc);
        invalidate();
    }

    private void clearSelectedOpacityOverride() {
        if (draftDoc == null || virtualController == null || selectedKey == null) {
            return;
        }
        VirtualGamepadLayoutProfile profile = getActiveProfile();
        VirtualGamepadElementLayout elem = profile.get(selectedKey);
        if (elem != null) {
            elem.opacity = null;
            profile.presetId = VirtualGamepadLayoutStore.PRESET_CUSTOM;
            virtualController.applyPreviewLayout(draftDoc);
            refreshInspectorUi();
            invalidate();
        }
    }

    private void hideSelectedControl() {
        if (draftDoc == null || virtualController == null || selectedKey == null) {
            return;
        }
        VirtualGamepadLayoutProfile profile = getActiveProfile();
        VirtualGamepadElementLayout elem = profile.get(selectedKey);
        if (elem != null) {
            elem.visible = false;
            profile.presetId = VirtualGamepadLayoutStore.PRESET_CUSTOM;
        }
        selectedKey = null;
        opacityScopeSelected = false;
        virtualController.applyPreviewLayout(draftDoc);
        refreshInspectorUi();
        invalidate();
    }

    private void restoreHiddenControl(String key) {
        if (draftDoc == null || virtualController == null || key == null) {
            return;
        }
        VirtualGamepadLayoutProfile profile = getActiveProfile();
        VirtualGamepadElementLayout elem = profile.get(key);
        if (elem == null) {
            return;
        }
        elem.visible = true;
        profile.presetId = VirtualGamepadLayoutStore.PRESET_CUSTOM;
        selectedKey = key;
        virtualController.applyPreviewLayout(draftDoc);
        refreshInspectorUi();
        invalidate();
    }

    @Override
    protected void onSizeChanged(int w, int h, int oldw, int oldh) {
        super.onSizeChanged(w, h, oldw, oldh);
        if (isOpen() && w > 0 && h > 0) {
            post(this::onHostBoundsChanged);
        }
    }

    @Override
    protected void onDraw(Canvas canvas) {
        super.onDraw(canvas);
        if (!isOpen() || virtualController == null || draftDoc == null) {
            return;
        }

        VirtualGamepadLayoutStore.SafeArea safe = virtualController.computeSafeArea();
        VirtualGamepadLayoutProfile profile = draftDoc.getProfile(safe.isPortrait());

        // 1. Alignment grid inside safe area
        int cols = 10;
        int rows = 10;
        for (int i = 1; i < cols; i++) {
            float x = safe.left + (safe.width() * i / cols);
            Paint p = (i == cols / 2) ? centerAxisPaint : gridPaint;
            canvas.drawLine(x, safe.top, x, safe.bottom, p);
        }
        for (int j = 1; j < rows; j++) {
            float y = safe.top + (safe.height() * j / rows);
            Paint p = (j == rows / 2) ? centerAxisPaint : gridPaint;
            canvas.drawLine(safe.left, y, safe.right, y, p);
        }

        // 2. Safe-area frame
        scratchRect.set(safe.left, safe.top, safe.right, safe.bottom);
        canvas.drawRoundRect(scratchRect, dp(8), dp(8), safeFramePaint);

        // 3. Outlines for visible elements and highlight for selected element
        VirtualGamepadLayoutStore.PixelRect selectedRect = null;
        VirtualGamepadElementLayout selectedElem = null;
        for (VirtualGamepadLayoutStore.ElementSpec spec : VirtualGamepadLayoutStore.getAllSpecs()) {
            VirtualGamepadElementLayout elem = profile.get(spec.key);
            if (elem == null || !elem.visible) {
                continue;
            }
            VirtualGamepadLayoutStore.PixelRect r = VirtualGamepadLayoutStore.resolveElementBounds(
                    safe, spec, elem);
            if (spec.key.equals(selectedKey)) {
                selectedRect = r;
                selectedElem = elem;
            } else {
                scratchRect.set(r.left, r.top, r.right(), r.bottom());
                canvas.drawRoundRect(scratchRect, dp(6), dp(6), elementOutlinePaint);
            }
        }

        if (selectedRect != null && selectedElem != null) {
            if (dragging) {
                canvas.drawLine(safe.left, selectedRect.centerY(), safe.right, selectedRect.centerY(), dragGuidePaint);
                canvas.drawLine(selectedRect.centerX(), safe.top, selectedRect.centerX(), safe.bottom, dragGuidePaint);
            }

            scratchRect.set(selectedRect.left, selectedRect.top, selectedRect.right(), selectedRect.bottom());
            canvas.drawRoundRect(scratchRect, dp(8), dp(8), selectedFillPaint);
            canvas.drawRoundRect(scratchRect, dp(8), dp(8), selectedStrokePaint);

            // Label pill above (or below if near top)
            String label = String.format(Locale.US, "%s · %.2fx",
                    VirtualGamepadLayoutStore.displayNameForKey(selectedKey), selectedElem.scale);
            float textW = badgeTextPaint.measureText(label);
            float pillW = textW + dp(14);
            float pillH = dp(20);
            float pillCx = Math.max(safe.left + pillW * 0.5f,
                    Math.min(safe.right - pillW * 0.5f, selectedRect.centerX()));
            float pillTop = selectedRect.top - pillH - dp(4);
            if (pillTop < safe.top) {
                pillTop = Math.min(safe.bottom - pillH, selectedRect.bottom() + dp(4));
            }
            scratchRect.set(pillCx - pillW * 0.5f, pillTop, pillCx + pillW * 0.5f, pillTop + pillH);
            canvas.drawRoundRect(scratchRect, dp(10), dp(10), badgeBgPaint);
            Paint.FontMetrics fm = badgeTextPaint.getFontMetrics();
            float textY = scratchRect.centerY() - (fm.ascent + fm.descent) * 0.5f;
            canvas.drawText(label, pillCx, textY, badgeTextPaint);
        }
    }

    @Override
    public boolean onTouchEvent(MotionEvent event) {
        if (!isOpen() || virtualController == null || draftDoc == null) {
            return false;
        }
        int action = event.getActionMasked();
        switch (action) {
            case MotionEvent.ACTION_DOWN: {
                activePointerId = event.getPointerId(0);
                downX = event.getX();
                downY = event.getY();
                dragging = false;

                VirtualGamepadLayoutStore.SafeArea safe = virtualController.computeSafeArea();
                VirtualGamepadLayoutProfile profile = draftDoc.getProfile(safe.isPortrait());
                String hitKey = findHitElementKey(downX, downY, safe, profile);
                dragKey = hitKey;
                if (hitKey != null) {
                    VirtualGamepadLayoutStore.ElementSpec spec = VirtualGamepadLayoutStore.getSpec(hitKey);
                    VirtualGamepadElementLayout elem = profile.get(hitKey);
                    if (spec != null && elem != null) {
                        VirtualGamepadLayoutStore.PixelRect r = VirtualGamepadLayoutStore.resolveElementBounds(
                                safe, spec, elem);
                        dragOffsetX = r.centerX() - downX;
                        dragOffsetY = r.centerY() - downY;
                    }
                    if (!hitKey.equals(selectedKey)) {
                        selectedKey = hitKey;
                        virtualController.applyPreviewLayout(draftDoc);
                        refreshInspectorUi();
                    }
                    invalidate();
                }
                return true;
            }
            case MotionEvent.ACTION_MOVE: {
                if (activePointerId == MotionEvent.INVALID_POINTER_ID || dragKey == null) {
                    return true;
                }
                int idx = event.findPointerIndex(activePointerId);
                if (idx < 0) {
                    return true;
                }
                float x = event.getX(idx);
                float y = event.getY(idx);
                if (!dragging) {
                    float dx = x - downX;
                    float dy = y - downY;
                    if (Math.hypot(dx, dy) >= touchSlopPx * 0.4f) {
                        dragging = true;
                    } else {
                        return true;
                    }
                }

                VirtualGamepadLayoutStore.SafeArea safe = virtualController.computeSafeArea();
                VirtualGamepadLayoutProfile profile = draftDoc.getProfile(safe.isPortrait());
                VirtualGamepadLayoutStore.ElementSpec spec = VirtualGamepadLayoutStore.getSpec(dragKey);
                VirtualGamepadElementLayout elem = profile.get(dragKey);
                if (spec != null && elem != null) {
                    float[] norm = VirtualGamepadLayoutStore.pixelCenterToNormalized(
                            safe, spec, elem.scale, x + dragOffsetX, y + dragOffsetY);
                    elem.cx = norm[0];
                    elem.cy = norm[1];
                    if (!VirtualGamepadLayoutStore.PRESET_CUSTOM.equals(profile.presetId)) {
                        profile.presetId = VirtualGamepadLayoutStore.PRESET_CUSTOM;
                        rebuildPresetChips(profile.presetId);
                    }
                    virtualController.applyPreviewLayout(draftDoc);
                    invalidate();
                }
                return true;
            }
            case MotionEvent.ACTION_POINTER_UP: {
                int pointerIndex = event.getActionIndex();
                if (event.getPointerId(pointerIndex) == activePointerId) {
                    finishDragOrTap();
                }
                return true;
            }
            case MotionEvent.ACTION_UP:
            case MotionEvent.ACTION_CANCEL: {
                finishDragOrTap();
                return true;
            }
            default:
                return true;
        }
    }

    private void finishDragOrTap() {
        if (!dragging && dragKey == null && selectedKey != null) {
            selectedKey = null;
            opacityScopeSelected = false;
            if (virtualController != null && draftDoc != null) {
                virtualController.applyPreviewLayout(draftDoc);
            }
            refreshInspectorUi();
        }
        resetDragState();
        invalidate();
    }

    private String findHitElementKey(
            float x,
            float y,
            VirtualGamepadLayoutStore.SafeArea safe,
            VirtualGamepadLayoutProfile profile) {
        float cushion = dp(8);
        String bestKey = null;
        float bestDistSq = Float.MAX_VALUE;

        // First check if the currently selected element was tapped directly
        if (selectedKey != null) {
            VirtualGamepadLayoutStore.ElementSpec selSpec = VirtualGamepadLayoutStore.getSpec(selectedKey);
            VirtualGamepadElementLayout selElem = profile.get(selectedKey);
            if (selSpec != null && selElem != null && selElem.visible) {
                VirtualGamepadLayoutStore.PixelRect r = VirtualGamepadLayoutStore.resolveElementBounds(
                        safe, selSpec, selElem);
                if (x >= r.left - cushion && x <= r.right() + cushion
                        && y >= r.top - cushion && y <= r.bottom() + cushion) {
                    return selectedKey;
                }
            }
        }

        // Otherwise pick the visible element whose center is closest to the touch point
        for (VirtualGamepadLayoutStore.ElementSpec spec : VirtualGamepadLayoutStore.getAllSpecs()) {
            VirtualGamepadElementLayout elem = profile.get(spec.key);
            if (elem == null || !elem.visible) {
                continue;
            }
            VirtualGamepadLayoutStore.PixelRect r = VirtualGamepadLayoutStore.resolveElementBounds(
                    safe, spec, elem);
            if (x >= r.left - cushion && x <= r.right() + cushion
                    && y >= r.top - cushion && y <= r.bottom() + cushion) {
                float dx = x - r.centerX();
                float dy = y - r.centerY();
                float distSq = dx * dx + dy * dy;
                if (distSq < bestDistSq) {
                    bestDistSq = distSq;
                    bestKey = spec.key;
                }
            }
        }
        return bestKey;
    }

    // ---- UI helpers ----

    private TextView makeCompactButton(String text, int textColor, int bgColor) {
        TextView tv = new TextView(getContext());
        tv.setText(text);
        tv.setTextColor(textColor);
        tv.setTextSize(11);
        tv.setSingleLine(true);
        tv.setGravity(Gravity.CENTER);
        tv.setPadding(dp(8), dp(5), dp(8), dp(5));
        tv.setBackground(SideLanternTheme.roundedRect(bgColor, dp(8)));
        return tv;
    }

    private TextView makeMiniChip(String text) {
        TextView tv = new TextView(getContext());
        tv.setText(text);
        tv.setTextSize(11);
        tv.setSingleLine(true);
        tv.setGravity(Gravity.CENTER);
        tv.setPadding(dp(8), dp(4), dp(8), dp(4));
        return tv;
    }

    private void styleMiniChip(TextView tv, boolean active, boolean enabled) {
        Context ctx = getContext();
        int onAccent = SideLanternTheme.isDarkMode(ctx) ? 0xFF0E1210 : Color.WHITE;
        tv.setEnabled(enabled);
        tv.setAlpha(enabled ? 1.0f : 0.4f);
        tv.setTextColor(active ? onAccent : SideLanternTheme.textPrimary(ctx));
        tv.setTypeface(null, active ? Typeface.BOLD : Typeface.NORMAL);
        tv.setBackground(SideLanternTheme.roundedRect(
                active ? SideLanternTheme.accent(ctx) : SideLanternTheme.surface(ctx), dp(8)));
    }

    private void tintSeekBar(SeekBar seekBar, Context context) {
        ColorStateList accentTint = ColorStateList.valueOf(SideLanternTheme.accent(context));
        seekBar.setProgressTintList(accentTint);
        seekBar.setThumbTintList(accentTint);
    }

    private void addWithLeftMargin(LinearLayout parent, View child, int leftMarginPx) {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        lp.leftMargin = leftMarginPx;
        parent.addView(child, lp);
    }

    private int dp(float v) {
        return SideLanternTheme.dp(getContext(), v);
    }
}
