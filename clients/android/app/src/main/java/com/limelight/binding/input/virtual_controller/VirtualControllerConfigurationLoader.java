/**
 * Created by Karim Mreisi.
 */

package com.limelight.binding.input.virtual_controller;

import android.content.Context;

import com.limelight.nvstream.input.ControllerPacket;
import com.limelight.preferences.PreferenceConfiguration;

import java.util.ArrayList;
import java.util.List;

public class VirtualControllerConfigurationLoader {
    public static final String OSC_PREFERENCE = "OSC";

    private static DigitalPad createDigitalPad(
            final VirtualController controller,
            final Context context) {

        DigitalPad digitalPad = new DigitalPad(controller, context);
        digitalPad.addDigitalPadListener(new DigitalPad.DigitalPadListener() {
            @Override
            public void onDirectionChange(int direction) {
                VirtualController.ControllerInputContext inputContext =
                        controller.getControllerInputContext();

                if ((direction & DigitalPad.DIGITAL_PAD_DIRECTION_LEFT) != 0) {
                    inputContext.inputMap |= ControllerPacket.LEFT_FLAG;
                }
                else {
                    inputContext.inputMap &= ~ControllerPacket.LEFT_FLAG;
                }
                if ((direction & DigitalPad.DIGITAL_PAD_DIRECTION_RIGHT) != 0) {
                    inputContext.inputMap |= ControllerPacket.RIGHT_FLAG;
                }
                else {
                    inputContext.inputMap &= ~ControllerPacket.RIGHT_FLAG;
                }
                if ((direction & DigitalPad.DIGITAL_PAD_DIRECTION_UP) != 0) {
                    inputContext.inputMap |= ControllerPacket.UP_FLAG;
                }
                else {
                    inputContext.inputMap &= ~ControllerPacket.UP_FLAG;
                }
                if ((direction & DigitalPad.DIGITAL_PAD_DIRECTION_DOWN) != 0) {
                    inputContext.inputMap |= ControllerPacket.DOWN_FLAG;
                }
                else {
                    inputContext.inputMap &= ~ControllerPacket.DOWN_FLAG;
                }

                controller.sendControllerInputContext();
            }
        });

        return digitalPad;
    }

    private static DigitalButton createDigitalButton(
            final int elementId,
            final int keyShort,
            final int keyLong,
            final int layer,
            final String text,
            final int icon,
            final VirtualController controller,
            final Context context) {
        DigitalButton button = new DigitalButton(controller, elementId, layer, context);
        button.setText(text);
        button.setIcon(icon);

        button.addDigitalButtonListener(new DigitalButton.DigitalButtonListener() {
            @Override
            public void onClick() {
                VirtualController.ControllerInputContext inputContext =
                        controller.getControllerInputContext();
                inputContext.inputMap |= keyShort;

                controller.sendControllerInputContext();
            }

            @Override
            public void onLongClick() {
                VirtualController.ControllerInputContext inputContext =
                        controller.getControllerInputContext();
                inputContext.inputMap |= keyLong;

                controller.sendControllerInputContext();
            }

            @Override
            public void onRelease() {
                VirtualController.ControllerInputContext inputContext =
                        controller.getControllerInputContext();
                inputContext.inputMap &= ~keyShort;
                inputContext.inputMap &= ~keyLong;

                controller.sendControllerInputContext();
            }
        });

        return button;
    }

    private static DigitalButton createLeftTrigger(
            final int layer,
            final String text,
            final int icon,
            final VirtualController controller,
            final Context context) {
        LeftTrigger button = new LeftTrigger(controller, layer, context);
        button.setText(text);
        button.setIcon(icon);
        return button;
    }

    private static DigitalButton createRightTrigger(
            final int layer,
            final String text,
            final int icon,
            final VirtualController controller,
            final Context context) {
        RightTrigger button = new RightTrigger(controller, layer, context);
        button.setText(text);
        button.setIcon(icon);
        return button;
    }

    private static AnalogStick createLeftStick(
            final VirtualController controller,
            final Context context) {
        return new LeftAnalogStick(controller, context);
    }

    private static AnalogStick createRightStick(
            final VirtualController controller,
            final Context context) {
        return new RightAnalogStick(controller, context);
    }


    /**
     * Instantiates all 16 canonical VirtualControllerElement controls for the controller.
     * Positioning, scaling, opacity, and visibility are applied from VirtualGamepadLayoutStore.
     */
    public static List<VirtualControllerElement> createAllElements(
            final VirtualController controller,
            final Context context) {
        PreferenceConfiguration config = PreferenceConfiguration.readPreferences(context);
        List<VirtualControllerElement> elements = new ArrayList<>(16);

        elements.add(createDigitalPad(controller, context));

        elements.add(createDigitalButton(
                VirtualControllerElement.EID_A,
                !config.flipFaceButtons ? ControllerPacket.A_FLAG : ControllerPacket.B_FLAG, 0, 1,
                !config.flipFaceButtons ? "A" : "B", -1, controller, context));

        elements.add(createDigitalButton(
                VirtualControllerElement.EID_B,
                config.flipFaceButtons ? ControllerPacket.A_FLAG : ControllerPacket.B_FLAG, 0, 1,
                config.flipFaceButtons ? "A" : "B", -1, controller, context));

        elements.add(createDigitalButton(
                VirtualControllerElement.EID_X,
                !config.flipFaceButtons ? ControllerPacket.X_FLAG : ControllerPacket.Y_FLAG, 0, 1,
                !config.flipFaceButtons ? "X" : "Y", -1, controller, context));

        elements.add(createDigitalButton(
                VirtualControllerElement.EID_Y,
                config.flipFaceButtons ? ControllerPacket.X_FLAG : ControllerPacket.Y_FLAG, 0, 1,
                config.flipFaceButtons ? "X" : "Y", -1, controller, context));

        elements.add(createLeftStick(controller, context));
        elements.add(createRightStick(controller, context));

        elements.add(createDigitalButton(
                VirtualControllerElement.EID_LB,
                ControllerPacket.LB_FLAG, 0, 1, "LB", -1, controller, context));

        elements.add(createDigitalButton(
                VirtualControllerElement.EID_RB,
                ControllerPacket.RB_FLAG, 0, 1, "RB", -1, controller, context));

        elements.add(createLeftTrigger(1, "LT", -1, controller, context));
        elements.add(createRightTrigger(1, "RT", -1, controller, context));

        elements.add(createDigitalButton(
                VirtualControllerElement.EID_LSB,
                ControllerPacket.LS_CLK_FLAG, 0, 1, "L3", -1, controller, context));

        elements.add(createDigitalButton(
                VirtualControllerElement.EID_RSB,
                ControllerPacket.RS_CLK_FLAG, 0, 1, "R3", -1, controller, context));

        elements.add(createDigitalButton(
                VirtualControllerElement.EID_START,
                ControllerPacket.PLAY_FLAG, 0, 3, "START", -1, controller, context));

        elements.add(createDigitalButton(
                VirtualControllerElement.EID_BACK,
                ControllerPacket.BACK_FLAG, 0, 2, "BACK", -1, controller, context));

        elements.add(createDigitalButton(
                VirtualControllerElement.EID_GDB,
                ControllerPacket.SPECIAL_BUTTON_FLAG, 0, 1, "GUIDE", -1, controller, context));

        return elements;
    }

    public static void createDefaultLayout(final VirtualController controller, final Context context) {
        controller.refreshLayout();
    }

    public static void saveProfile(final VirtualController controller, final Context context) {
        VirtualGamepadLayoutDocument doc = controller.getActiveLayoutDocument();
        if (doc != null) {
            VirtualGamepadLayoutStore.save(context, doc);
        }
    }

    public static void loadFromPreferences(final VirtualController controller, final Context context) {
        controller.applyLayoutDocument(VirtualGamepadLayoutStore.load(context));
    }
}
