package com.limelight.ui;

import android.app.Activity;
import android.content.Context;
import android.content.res.Configuration;
import android.graphics.Color;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.util.TypedValue;
import android.view.View;
import android.view.Window;

/**
 * Shared SideLantern adaptive light/dark color palette (pine-green brand accent,
 * warm gold secondary, soft neutral surfaces) matching the SideLantern design system.
 */
public final class SideLanternTheme {
    public static final int ACCENT_PINE_LIGHT = 0xFF206247;
    public static final int ACCENT_PINE_DARK = 0xFF9BD5AD;
    public static final int ACCENT_BLUE = ACCENT_PINE_DARK;
    public static final int ACCENT_BLUE_LIGHT = ACCENT_PINE_LIGHT;
    public static final int ACCENT_PURPLE = 0xFF206247;
    public static final int ACCENT_GOLD_LIGHT = 0xFFC98A1A;
    public static final int ACCENT_GOLD_DARK = 0xFFFFE29E;
    public static final int STATUS_GREEN = 0xFF206247;
    public static final int STATUS_GREEN_BRIGHT = 0xFF34C759;
    public static final int STATUS_ORANGE = 0xFFC98A1A;
    public static final int STATUS_GRAY = 0xFF8E8E93;
    public static final int DANGER_RED_LIGHT = 0xFFC62828;
    public static final int DANGER_RED_DARK = 0xFFFF6B6B;
    public static final int DANGER_RED = DANGER_RED_DARK;
    public static final int BRAND_GREEN = 0xFF206247;

    private SideLanternTheme() {}

    public static boolean isDarkMode(Context context) {
        int mode = context.getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK;
        return mode == Configuration.UI_MODE_NIGHT_YES;
    }

    public static int background(Context context) {
        return isDarkMode(context) ? 0xFF0E1210 : 0xFFF2F5F4;
    }

    public static int surface(Context context) {
        return isDarkMode(context) ? 0xFF1A221E : 0xFFFFFFFF;
    }

    public static int secondarySurface(Context context) {
        return isDarkMode(context) ? 0xFF222C26 : 0xFFE7ECE9;
    }

    public static int textPrimary(Context context) {
        return isDarkMode(context) ? 0xFFEBF2EC : 0xFF17241D;
    }

    public static int textSecondary(Context context) {
        return isDarkMode(context) ? 0xFF9EB0A3 : 0xFF5A6B60;
    }

    public static int divider(Context context) {
        return isDarkMode(context) ? 0xFF2A3630 : 0xFFD6DFDA;
    }

    public static int accent(Context context) {
        return isDarkMode(context) ? ACCENT_PINE_DARK : ACCENT_PINE_LIGHT;
    }

    /**
     * Brand accent color (adaptive pine green). Preserved method name for callers.
     */
    public static int accentBlue(Context context) {
        return accent(context);
    }

    public static int accentGold(Context context) {
        return isDarkMode(context) ? ACCENT_GOLD_DARK : ACCENT_GOLD_LIGHT;
    }

    public static int dangerRed(Context context) {
        return isDarkMode(context) ? DANGER_RED_DARK : DANGER_RED_LIGHT;
    }

    public static void applySystemBarAppearance(Activity activity) {
        if (activity == null) {
            return;
        }
        Window window = activity.getWindow();
        if (window == null) {
            return;
        }
        int bg = background(activity);
        window.setStatusBarColor(bg);
        window.setNavigationBarColor(bg);
        View decor = window.getDecorView();
        if (decor == null) {
            return;
        }
        int flags = decor.getSystemUiVisibility();
        boolean light = !isDarkMode(activity);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            if (light) {
                flags |= View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR;
            } else {
                flags &= ~View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR;
            }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            if (light) {
                flags |= View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR;
            } else {
                flags &= ~View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR;
            }
        }
        decor.setSystemUiVisibility(flags);
    }

    public static int dp(Context context, float dp) {
        return Math.round(TypedValue.applyDimension(
                TypedValue.COMPLEX_UNIT_DIP, dp, context.getResources().getDisplayMetrics()));
    }

    public static GradientDrawable roundedRect(int fillColor, float radiusPx) {
        GradientDrawable d = new GradientDrawable();
        d.setColor(fillColor);
        d.setCornerRadius(radiusPx);
        return d;
    }

    public static GradientDrawable roundedRectBordered(int fillColor, int strokeColor, int strokePx, float radiusPx) {
        GradientDrawable d = new GradientDrawable();
        d.setColor(fillColor);
        d.setCornerRadius(radiusPx);
        d.setStroke(strokePx, strokeColor);
        return d;
    }

    public static GradientDrawable pillButtonBg(Context context) {
        int brand = accent(context);
        int fill = (brand & 0x00FFFFFF) | (isDarkMode(context) ? 0x26000000 : 0x1A000000);
        int stroke = (brand & 0x00FFFFFF) | 0x45000000;
        return roundedRectBordered(fill, stroke, dp(context, 1), dp(context, 999));
    }

    public static GradientDrawable coverPlaceholderGradient() {
        GradientDrawable d = new GradientDrawable(
                GradientDrawable.Orientation.TL_BR,
                new int[]{0xFF174432, 0xFF2B6B51});
        return d;
    }

    public static int withAlpha(int color, int alpha) {
        return Color.argb(alpha, Color.red(color), Color.green(color), Color.blue(color));
    }
}
