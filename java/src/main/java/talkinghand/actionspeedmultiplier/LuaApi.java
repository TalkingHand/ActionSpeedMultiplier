package talkinghand.actionspeedmultiplier;

import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.List;

import me.zed_0xff.zombie_buddy.Exposer;
import zombie.characters.IsoPlayer;
import se.krka.kahlua.vm.KahluaTable;
import zombie.core.BuildAction;
import zombie.core.Transaction;
import zombie.inventory.InventoryItem;
import zombie.inventory.ItemContainer;
import zombie.iso.IsoDirections;
import zombie.network.packets.ItemTransactionPacket;

/** Lua table ActionSpeedMultiplier, for the console and tests. */
@Exposer.LuaClass(name = "ActionSpeedMultiplier")
public class LuaApi {
    public static double multiplier() {
        return Speed.multiplier();
    }

    public static double applied() {
        return Speed.applied;
    }

    /**
     * The duration (ms) a server would give this transfer, built the way TransactionManager builds a
     * request. vanilla=true reads it with the patch bypassed. -1 when the private method can't be called.
     */
    public static double batched() {
        return Speed.batched;
    }

    public static double bulkSize() {
        return Speed.bulkSize();
    }

    /**
     * The duration (ms) a server would give this transfer, built the way TransactionManager builds a
     * request. vanilla=true reads it with the patch bypassed. -1 when the private method can't be called.
     */
    public static double serverDuration(Object player, Object item, Object source, Object destination, boolean vanilla) {
        List<Object> items = new ArrayList<>();
        items.add(item);
        return serverDurationList(player, items, source, destination, vanilla ? 1 : 0);
    }

    /**
     * Same for several items in one transaction (a batch). items: a java.util.List of InventoryItem
     * (ArrayList.new() in Lua). mode 0 = patched (sum / multiplier), 1 = vanilla (slowest item,
     * undivided), 2 = sum undivided.
     */
    public static double serverDurationList(Object player, Object items, Object source, Object destination, int mode) {
        ItemTransactionPacket t = new ItemTransactionPacket();
        List<InventoryItem> list = new ArrayList<>();
        for (Object o : (List<?>) items) {
            list.add((InventoryItem) o);
        }
        boolean wasBypass = Speed.bypass;
        boolean wasNoDivide = Speed.noDivide;
        Speed.bypass = mode == 1;
        Speed.noDivide = mode == 2;
        try {
            t.set((IsoPlayer) player, list, (ItemContainer) source, (ItemContainer) destination, null, IsoDirections.N, 0.0F, 0.0F, 0.0F);
            Method m = Transaction.class.getDeclaredMethod("getDuration");
            m.setAccessible(true);
            return ((Float) m.invoke(t)).doubleValue();
        } catch (ReflectiveOperationException | RuntimeException e) {
            System.out.println("[ActionSpeedMultiplier] serverDuration failed: " + e);
            return -1.0;
        } finally {
            Speed.bypass = wasBypass;
            Speed.noDivide = wasNoDivide;
        }
    }
    public static double buildApplied() {
        return Speed.buildApplied;
    }

    /**
     * The duration (ms) a server would give a build (BuildAction.getDuration, patched). item: the build object
     * (a Lua table whose metatable has Type, like ISWoodenWall). vanilla=true reads it with the patch bypassed.
     * -1 on failure.
     */
    public static double buildDuration(Object player, Object item, boolean vanilla) {
        boolean wasBypass = Speed.bypass;
        Speed.bypass = vanilla;
        try {
            IsoPlayer p = (IsoPlayer) player;
            BuildAction a = new BuildAction();
            a.set(p, p.getX(), p.getY(), p.getZ(), false, "", (KahluaTable) item);
            return a.getDuration();
        } catch (RuntimeException e) {
            System.out.println("[ActionSpeedMultiplier] buildDuration failed: " + e);
            return -1.0;
        } finally {
            Speed.bypass = wasBypass;
        }
    }
}
