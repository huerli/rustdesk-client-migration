#include "cm_status_bar.h"

#include <gio/gio.h>

#include <cmath>
#include <cstdint>
#include <cstring>
#include <map>
#include <string>
#include <vector>

namespace {

constexpr const char* kWatcherBusName = "org.kde.StatusNotifierWatcher";
constexpr const char* kWatcherObjectPath = "/StatusNotifierWatcher";
constexpr const char* kWatcherInterface = "org.kde.StatusNotifierWatcher";

constexpr const char* kSniObjectPath = "/StatusNotifierItem";
constexpr const char* kSniInterface = "org.kde.StatusNotifierItem";

constexpr const char* kMenuObjectPath = "/MenuBar";
constexpr const char* kMenuInterface = "com.canonical.dbusmenu";

constexpr guint kInitProbeTimeoutMs = 600;

// Intentionally omit `Activate` so Ubuntu's `ubuntu-appindicators` treats
// single primary clicks as immediate menu opens (no double-click delay), while
// middle clicks trigger `SecondaryActivate` / `XAyatanaSecondaryActivate`.
constexpr const char* kSniIntrospectionXml =
    "<node>"
    "  <interface name='org.kde.StatusNotifierItem'>"
    "    <property name='Category' type='s' access='read'/>"
    "    <property name='Id' type='s' access='read'/>"
    "    <property name='Title' type='s' access='read'/>"
    "    <property name='Status' type='s' access='read'/>"
    "    <property name='WindowId' type='i' access='read'/>"
    "    <property name='IconThemePath' type='s' access='read'/>"
    "    <property name='Menu' type='o' access='read'/>"
    "    <property name='ItemIsMenu' type='b' access='read'/>"
    "    <property name='IconName' type='s' access='read'/>"
    "    <property name='IconPixmap' type='a(iiay)' access='read'/>"
    "    <property name='IconAccessibleDesc' type='s' access='read'/>"
    "    <property name='OverlayIconName' type='s' access='read'/>"
    "    <property name='OverlayIconPixmap' type='a(iiay)' access='read'/>"
    "    <property name='AttentionIconName' type='s' access='read'/>"
    "    <property name='AttentionIconPixmap' type='a(iiay)' access='read'/>"
    "    <property name='AttentionMovieName' type='s' access='read'/>"
    "    <property name='XAyatanaLabel' type='s' access='read'/>"
    "    <property name='XAyatanaLabelGuide' type='s' access='read'/>"
    "    <method name='ContextMenu'>"
    "      <arg name='x' type='i' direction='in'/>"
    "      <arg name='y' type='i' direction='in'/>"
    "    </method>"
    "    <method name='SecondaryActivate'>"
    "      <arg name='x' type='i' direction='in'/>"
    "      <arg name='y' type='i' direction='in'/>"
    "    </method>"
    "    <method name='XAyatanaSecondaryActivate'>"
    "      <arg name='timestamp' type='u' direction='in'/>"
    "    </method>"
    "    <method name='Scroll'>"
    "      <arg name='delta' type='i' direction='in'/>"
    "      <arg name='orientation' type='s' direction='in'/>"
    "    </method>"
    "    <method name='ProvideXdgActivationToken'>"
    "      <arg name='token' type='s' direction='in'/>"
    "    </method>"
    "    <signal name='NewIcon'/>"
    "    <signal name='NewStatus'>"
    "      <arg name='status' type='s'/>"
    "    </signal>"
    "    <signal name='XAyatanaNewLabel'>"
    "      <arg name='label' type='s'/>"
    "      <arg name='guide' type='s'/>"
    "    </signal>"
    "  </interface>"
    "</node>";

constexpr const char* kMenuIntrospectionXml =
    "<node>"
    "  <interface name='com.canonical.dbusmenu'>"
    "    <property name='Version' type='u' access='read'/>"
    "    <property name='TextDirection' type='s' access='read'/>"
    "    <property name='Status' type='s' access='read'/>"
    "    <property name='IconThemePath' type='as' access='read'/>"
    "    <method name='GetLayout'>"
    "      <arg name='parentId' type='i' direction='in'/>"
    "      <arg name='recursionDepth' type='i' direction='in'/>"
    "      <arg name='propertyNames' type='as' direction='in'/>"
    "      <arg name='revision' type='u' direction='out'/>"
    "      <arg name='layout' type='(ia{sv}av)' direction='out'/>"
    "    </method>"
    "    <method name='GetGroupProperties'>"
    "      <arg name='ids' type='ai' direction='in'/>"
    "      <arg name='propertyNames' type='as' direction='in'/>"
    "      <arg name='properties' type='a(ia{sv})' direction='out'/>"
    "    </method>"
    "    <method name='GetProperty'>"
    "      <arg name='id' type='i' direction='in'/>"
    "      <arg name='name' type='s' direction='in'/>"
    "      <arg name='value' type='v' direction='out'/>"
    "    </method>"
    "    <method name='Event'>"
    "      <arg name='id' type='i' direction='in'/>"
    "      <arg name='eventId' type='s' direction='in'/>"
    "      <arg name='data' type='v' direction='in'/>"
    "      <arg name='timestamp' type='u' direction='in'/>"
    "    </method>"
    "    <method name='EventGroup'>"
    "      <arg name='events' type='a(isvu)' direction='in'/>"
    "      <arg name='idErrors' type='ai' direction='out'/>"
    "    </method>"
    "    <method name='AboutToShow'>"
    "      <arg name='id' type='i' direction='in'/>"
    "      <arg name='needUpdate' type='b' direction='out'/>"
    "    </method>"
    "    <method name='AboutToShowGroup'>"
    "      <arg name='ids' type='ai' direction='in'/>"
    "      <arg name='updatesNeeded' type='ai' direction='out'/>"
    "      <arg name='idErrors' type='ai' direction='out'/>"
    "    </method>"
    "    <signal name='LayoutUpdated'>"
    "      <arg name='revision' type='u'/>"
    "      <arg name='parent' type='i'/>"
    "    </signal>"
    "    <signal name='ItemsPropertiesUpdated'>"
    "      <arg name='updatedProps' type='a(ia{sv})'/>"
    "      <arg name='removedProps' type='a(ias)'/>"
    "    </signal>"
    "  </interface>"
    "</node>";

enum class IconKind {
  kConnected = 0,
  kConnectedUnread = 1,
  kPending = 2,
  kVoice = 3,
  kDisconnected = 4,
};

struct MenuNode {
  int32_t id = 0;
  std::string action;
  std::string label;
  std::string type;
  bool enabled = true;
  std::string toggle_type;
  int32_t toggle_state = -1;
  std::vector<MenuNode> children;

  bool operator==(const MenuNode& other) const {
    return id == other.id && action == other.action && label == other.label &&
           type == other.type && enabled == other.enabled &&
           toggle_type == other.toggle_type &&
           toggle_state == other.toggle_state && children == other.children;
  }
};

struct RgbaColor {
  double r;
  double g;
  double b;
  double a;
};

void BlendOver(RgbaColor& dst, const RgbaColor& src) {
  if (src.a <= 0.0) return;
  const double out_a = src.a + dst.a * (1.0 - src.a);
  if (out_a <= 0.0) {
    dst = {0.0, 0.0, 0.0, 0.0};
    return;
  }
  dst.r = (src.r * src.a + dst.r * dst.a * (1.0 - src.a)) / out_a;
  dst.g = (src.g * src.a + dst.g * dst.a * (1.0 - src.a)) / out_a;
  dst.b = (src.b * src.a + dst.b * dst.a * (1.0 - src.a)) / out_a;
  dst.a = out_a;
}

uint8_t ClampByte(double v) {
  if (v <= 0.0) return 0;
  if (v >= 1.0) return 255;
  return static_cast<uint8_t>(std::lround(v * 255.0));
}

std::vector<uint8_t> RenderStatusIconArgb32(IconKind kind, int size) {
  std::vector<uint8_t> buf(static_cast<size_t>(size * size * 4), 0);

  RgbaColor core{34.0 / 255.0, 197.0 / 255.0, 94.0 / 255.0, 1.0};
  bool hollow = false;
  bool unread_pip = false;

  switch (kind) {
    case IconKind::kConnected:
      core = {34.0 / 255.0, 197.0 / 255.0, 94.0 / 255.0, 1.0};
      break;
    case IconKind::kConnectedUnread:
      core = {34.0 / 255.0, 197.0 / 255.0, 94.0 / 255.0, 1.0};
      unread_pip = true;
      break;
    case IconKind::kPending:
      core = {245.0 / 255.0, 158.0 / 255.0, 11.0 / 255.0, 1.0};
      break;
    case IconKind::kVoice:
      core = {59.0 / 255.0, 130.0 / 255.0, 246.0 / 255.0, 1.0};
      break;
    case IconKind::kDisconnected:
      core = {148.0 / 255.0, 163.0 / 255.0, 184.0 / 255.0, 1.0};
      hollow = true;
      break;
  }

  const double cx = size * 0.5;
  const double cy = size * 0.5;
  const double halo_r = size * 0.40;
  const double core_r = size * 0.25;
  const double inner_hole_r = size * 0.14;
  const double highlight_cx = cx - size * 0.06;
  const double highlight_cy = cy - size * 0.07;
  const double highlight_r = size * 0.09;

  const double pip_cx = size * 0.76;
  const double pip_cy = size * 0.24;
  const double pip_ring_r = size * 0.19;
  const double pip_r = size * 0.14;

  const int kSamples = 4;
  const double inv_samples = 1.0 / static_cast<double>(kSamples * kSamples);

  for (int y = 0; y < size; ++y) {
    for (int x = 0; x < size; ++x) {
      double acc_r = 0.0;
      double acc_g = 0.0;
      double acc_b = 0.0;
      double acc_a = 0.0;

      for (int sy = 0; sy < kSamples; ++sy) {
        for (int sx = 0; sx < kSamples; ++sx) {
          const double px = x + (sx + 0.5) / kSamples;
          const double py = y + (sy + 0.5) / kSamples;
          const double dx = px - cx;
          const double dy = py - cy;
          const double dist = std::sqrt(dx * dx + dy * dy);

          RgbaColor sample{0.0, 0.0, 0.0, 0.0};

          if (hollow) {
            if (dist <= core_r && dist >= inner_hole_r) {
              BlendOver(sample, core);
            }
          } else {
            if (dist <= halo_r) {
              const double t = 1.0 - (dist / halo_r);
              const double halo_a = 0.34 * t * t;
              BlendOver(sample, {core.r, core.g, core.b, halo_a});
            }
            if (dist <= core_r) {
              BlendOver(sample, core);
              const double hdx = px - highlight_cx;
              const double hdy = py - highlight_cy;
              const double hdist = std::sqrt(hdx * hdx + hdy * hdy);
              if (hdist <= highlight_r) {
                const double ht = 1.0 - (hdist / highlight_r);
                BlendOver(sample, {1.0, 1.0, 1.0, 0.28 * ht});
              }
            }
          }

          if (unread_pip) {
            const double pdx = px - pip_cx;
            const double pdy = py - pip_cy;
            const double pdist = std::sqrt(pdx * pdx + pdy * pdy);
            if (pdist <= pip_ring_r) {
              sample = {0.0, 0.0, 0.0, 0.0};
            }
            if (pdist <= pip_r) {
              BlendOver(sample,
                        {239.0 / 255.0, 68.0 / 255.0, 68.0 / 255.0, 1.0});
            }
          }

          acc_r += sample.r * sample.a;
          acc_g += sample.g * sample.a;
          acc_b += sample.b * sample.a;
          acc_a += sample.a;
        }
      }

      const double avg_a = acc_a * inv_samples;
      uint8_t out_a = ClampByte(avg_a);
      uint8_t out_r = 0;
      uint8_t out_g = 0;
      uint8_t out_b = 0;
      if (acc_a > 1e-6) {
        out_r = ClampByte(acc_r / acc_a);
        out_g = ClampByte(acc_g / acc_a);
        out_b = ClampByte(acc_b / acc_a);
      }
      const size_t offset = static_cast<size_t>((y * size + x) * 4);
      // KDE StatusNotifierItem IconPixmap uses big-endian ARGB32 bytes.
      buf[offset + 0] = out_a;
      buf[offset + 1] = out_r;
      buf[offset + 2] = out_g;
      buf[offset + 3] = out_b;
    }
  }
  return buf;
}

GVariant* BuildPixmapVariantForKind(IconKind kind) {
  GVariantBuilder list;
  g_variant_builder_init(&list, G_VARIANT_TYPE("a(iiay)"));
  const int sizes[2] = {16, 32};
  for (int i = 0; i < 2; ++i) {
    const int s = sizes[i];
    std::vector<uint8_t> pixels = RenderStatusIconArgb32(kind, s);
    GVariant* bytes = g_variant_new_fixed_array(
        G_VARIANT_TYPE_BYTE, pixels.data(), pixels.size(), sizeof(uint8_t));
    GVariant* tuple_children[3] = {
        g_variant_new_int32(s),
        g_variant_new_int32(s),
        bytes,
    };
    g_variant_builder_add_value(&list, g_variant_new_tuple(tuple_children, 3));
  }
  return g_variant_ref_sink(g_variant_builder_end(&list));
}

IconKind ParseIconKind(const char* name) {
  if (name == nullptr) return IconKind::kConnected;
  if (strcmp(name, "connected_unread") == 0) return IconKind::kConnectedUnread;
  if (strcmp(name, "pending") == 0) return IconKind::kPending;
  if (strcmp(name, "voice") == 0) return IconKind::kVoice;
  if (strcmp(name, "disconnected") == 0) return IconKind::kDisconnected;
  return IconKind::kConnected;
}

std::string ReadStringField(FlValue* map, const char* key) {
  FlValue* val = fl_value_lookup_string(map, key);
  if (val != nullptr && fl_value_get_type(val) == FL_VALUE_TYPE_STRING) {
    const char* s = fl_value_get_string(val);
    return s != nullptr ? std::string(s) : std::string();
  }
  return std::string();
}

bool ReadBoolField(FlValue* map, const char* key, bool fallback) {
  FlValue* val = fl_value_lookup_string(map, key);
  if (val != nullptr && fl_value_get_type(val) == FL_VALUE_TYPE_BOOL) {
    return fl_value_get_bool(val);
  }
  return fallback;
}

int32_t ReadIntField(FlValue* map, const char* key, int32_t fallback) {
  FlValue* val = fl_value_lookup_string(map, key);
  if (val != nullptr && fl_value_get_type(val) == FL_VALUE_TYPE_INT) {
    return static_cast<int32_t>(fl_value_get_int(val));
  }
  return fallback;
}

void ParseMenuList(FlValue* list, std::vector<MenuNode>* out,
                   std::map<int32_t, std::string>* actions) {
  if (list == nullptr || fl_value_get_type(list) != FL_VALUE_TYPE_LIST) return;
  const size_t len = fl_value_get_length(list);
  out->reserve(len);
  for (size_t i = 0; i < len; ++i) {
    FlValue* item = fl_value_get_list_value(list, i);
    if (item == nullptr || fl_value_get_type(item) != FL_VALUE_TYPE_MAP) {
      continue;
    }
    MenuNode node;
    node.id = ReadIntField(item, "id", 0);
    node.action = ReadStringField(item, "action");
    node.label = ReadStringField(item, "label");
    node.type = ReadStringField(item, "type");
    if (node.type.empty()) node.type = "standard";
    node.enabled = ReadBoolField(item, "enabled", true);
    node.toggle_type = ReadStringField(item, "toggleType");
    node.toggle_state = ReadIntField(item, "toggleState", -1);

    if (node.id != 0 && !node.action.empty()) {
      (*actions)[node.id] = node.action;
    }

    FlValue* children = fl_value_lookup_string(item, "children");
    if (children != nullptr) {
      ParseMenuList(children, &node.children, actions);
    }
    out->push_back(std::move(node));
  }
}

const MenuNode* FindMenuNode(const MenuNode& root, int32_t id) {
  if (root.id == id) return &root;
  for (const auto& child : root.children) {
    const MenuNode* found = FindMenuNode(child, id);
    if (found != nullptr) return found;
  }
  return nullptr;
}

GVariant* BuildNodePropsVariant(const MenuNode& node) {
  GVariantBuilder dict;
  g_variant_builder_init(&dict, G_VARIANT_TYPE("a{sv}"));
  if (node.id == 0) {
    g_variant_builder_add(&dict, "{sv}", "children-display",
                          g_variant_new_string("submenu"));
    return g_variant_builder_end(&dict);
  }
  if (node.type == "separator") {
    g_variant_builder_add(&dict, "{sv}", "type",
                          g_variant_new_string("separator"));
    g_variant_builder_add(&dict, "{sv}", "visible",
                          g_variant_new_boolean(TRUE));
    return g_variant_builder_end(&dict);
  }
  g_variant_builder_add(&dict, "{sv}", "type",
                        g_variant_new_string("standard"));
  g_variant_builder_add(&dict, "{sv}", "label",
                        g_variant_new_string(node.label.c_str()));
  g_variant_builder_add(&dict, "{sv}", "enabled",
                        g_variant_new_boolean(node.enabled ? TRUE : FALSE));
  g_variant_builder_add(&dict, "{sv}", "visible",
                        g_variant_new_boolean(TRUE));
  if (node.type == "submenu" || !node.children.empty()) {
    g_variant_builder_add(&dict, "{sv}", "children-display",
                          g_variant_new_string("submenu"));
  }
  if (!node.toggle_type.empty() && node.toggle_state >= 0) {
    g_variant_builder_add(&dict, "{sv}", "toggle-type",
                          g_variant_new_string(node.toggle_type.c_str()));
    g_variant_builder_add(&dict, "{sv}", "toggle-state",
                          g_variant_new_int32(node.toggle_state));
  }
  return g_variant_builder_end(&dict);
}

GVariant* BuildSinglePropertyValue(const MenuNode& node, const char* name) {
  if (name == nullptr) return nullptr;
  if (strcmp(name, "type") == 0) {
    return g_variant_new_string(node.type == "separator" ? "separator"
                                                         : "standard");
  }
  if (strcmp(name, "label") == 0) {
    return g_variant_new_string(node.label.c_str());
  }
  if (strcmp(name, "enabled") == 0) {
    return g_variant_new_boolean(node.enabled ? TRUE : FALSE);
  }
  if (strcmp(name, "visible") == 0) {
    return g_variant_new_boolean(TRUE);
  }
  if (strcmp(name, "children-display") == 0 &&
      (node.id == 0 || node.type == "submenu" || !node.children.empty())) {
    return g_variant_new_string("submenu");
  }
  if (strcmp(name, "toggle-type") == 0 && !node.toggle_type.empty()) {
    return g_variant_new_string(node.toggle_type.c_str());
  }
  if (strcmp(name, "toggle-state") == 0 && node.toggle_state >= 0) {
    return g_variant_new_int32(node.toggle_state);
  }
  return nullptr;
}

GVariant* BuildLayoutTuple(const MenuNode& node, int32_t depth) {
  GVariantBuilder children_builder;
  g_variant_builder_init(&children_builder, G_VARIANT_TYPE("av"));
  if (depth != 0) {
    const int32_t next_depth = depth < 0 ? -1 : depth - 1;
    for (const auto& child : node.children) {
      g_variant_builder_add(&children_builder, "v",
                            BuildLayoutTuple(child, next_depth));
    }
  }
  GVariant* tuple_items[3] = {
      g_variant_new_int32(node.id),
      BuildNodePropsVariant(node),
      g_variant_builder_end(&children_builder),
  };
  return g_variant_new_tuple(tuple_items, 3);
}

}  // namespace

class CmStatusBar {
 public:
  explicit CmStatusBar(FlMethodChannel* host_channel)
      : host_channel_(host_channel) {
    if (host_channel_ != nullptr) {
      g_object_ref(host_channel_);
    }
    cancellable_ = g_cancellable_new();
    root_menu_.id = 0;
    root_menu_.type = "submenu";

    for (int i = 0; i < 5; ++i) {
      icon_pixmaps_[i] = BuildPixmapVariantForKind(static_cast<IconKind>(i));
    }

    sni_node_info_ = g_dbus_node_info_new_for_xml(kSniIntrospectionXml, nullptr);
    menu_node_info_ =
        g_dbus_node_info_new_for_xml(kMenuIntrospectionXml, nullptr);

    g_bus_get(G_BUS_TYPE_SESSION, cancellable_, OnSessionBusReady, this);
  }

  ~CmStatusBar() {
    destroyed_ = true;
    ResolvePendingInitCalls(false);
    if (init_timeout_id_ != 0) {
      g_source_remove(init_timeout_id_);
      init_timeout_id_ = 0;
    }
    if (cancellable_ != nullptr) {
      g_cancellable_cancel(cancellable_);
      g_object_unref(cancellable_);
      cancellable_ = nullptr;
    }
    if (connection_ != nullptr) {
      if (visible_) {
        visible_ = false;
        EmitSniStatus("Passive");
      }
      if (host_reg_sub_id_ != 0) {
        g_dbus_connection_signal_unsubscribe(connection_, host_reg_sub_id_);
        host_reg_sub_id_ = 0;
      }
      if (host_unreg_sub_id_ != 0) {
        g_dbus_connection_signal_unsubscribe(connection_, host_unreg_sub_id_);
        host_unreg_sub_id_ = 0;
      }
      if (watcher_watch_id_ != 0) {
        g_bus_unwatch_name(watcher_watch_id_);
        watcher_watch_id_ = 0;
      }
      if (sni_reg_id_ != 0) {
        g_dbus_connection_unregister_object(connection_, sni_reg_id_);
        sni_reg_id_ = 0;
      }
      if (menu_reg_id_ != 0) {
        g_dbus_connection_unregister_object(connection_, menu_reg_id_);
        menu_reg_id_ = 0;
      }
      g_object_unref(connection_);
      connection_ = nullptr;
    }
    if (sni_node_info_ != nullptr) {
      g_dbus_node_info_unref(sni_node_info_);
      sni_node_info_ = nullptr;
    }
    if (menu_node_info_ != nullptr) {
      g_dbus_node_info_unref(menu_node_info_);
      menu_node_info_ = nullptr;
    }
    for (int i = 0; i < 5; ++i) {
      if (icon_pixmaps_[i] != nullptr) {
        g_variant_unref(icon_pixmaps_[i]);
        icon_pixmaps_[i] = nullptr;
      }
    }
    if (host_channel_ != nullptr) {
      g_object_unref(host_channel_);
      host_channel_ = nullptr;
    }
  }

  void HandleInit(FlMethodCall* method_call) {
    if (probe_settled_) {
      g_autoptr(FlValue) result = fl_value_new_bool(available_);
      fl_method_call_respond_success(method_call, result, nullptr);
      return;
    }
    g_object_ref(method_call);
    pending_init_calls_.push_back(method_call);
    if (init_timeout_id_ == 0) {
      init_timeout_id_ =
          g_timeout_add(kInitProbeTimeoutMs, OnInitProbeTimeout, this);
    }
  }

  void HandleUpdate(FlMethodCall* method_call) {
    FlValue* args = fl_value_get_type(fl_method_call_get_args(method_call)) ==
                            FL_VALUE_TYPE_MAP
                        ? fl_method_call_get_args(method_call)
                        : nullptr;
    if (args != nullptr) {
      const bool next_visible = ReadBoolField(args, "visible", false);
      const std::string next_label = ReadStringField(args, "label");
      const std::string icon_name = ReadStringField(args, "icon");
      const IconKind next_icon = ParseIconKind(icon_name.c_str());

      std::vector<MenuNode> next_children;
      std::map<int32_t, std::string> next_actions;
      FlValue* menu_val = fl_value_lookup_string(args, "menu");
      if (menu_val != nullptr) {
        ParseMenuList(menu_val, &next_children, &next_actions);
      }

      const bool icon_changed = next_icon != icon_kind_;
      const bool label_changed = next_label != label_;
      const bool status_changed = next_visible != visible_;
      const bool menu_changed = next_children != root_menu_.children;

      icon_kind_ = next_icon;
      label_ = next_label;
      visible_ = next_visible;
      if (menu_changed) {
        root_menu_.children = std::move(next_children);
        action_by_id_ = std::move(next_actions);
        ++menu_revision_;
      }

      if (connection_ != nullptr && sni_reg_id_ != 0) {
        if (visible_ && icon_changed) {
          EmitSniNewIcon();
        }
        if (visible_ && label_changed) {
          EmitSniNewLabel();
        }
        if (menu_changed) {
          EmitMenuLayoutUpdated();
        }
        if (status_changed) {
          if (visible_) {
            if (!icon_changed) EmitSniNewIcon();
            if (!label_changed) EmitSniNewLabel();
          }
          EmitSniStatus(visible_ ? "Active" : "Passive");
        }
      }
    }

    g_autoptr(FlValue) result = fl_value_new_bool(available_);
    fl_method_call_respond_success(method_call, result, nullptr);
  }

  void HandleClear(FlMethodCall* method_call) {
    const bool was_visible = visible_;
    visible_ = false;
    label_.clear();
    if (!root_menu_.children.empty()) {
      root_menu_.children.clear();
      action_by_id_.clear();
      ++menu_revision_;
      EmitMenuLayoutUpdated();
    }
    if (was_visible) {
      EmitSniStatus("Passive");
    }
    g_autoptr(FlValue) result = fl_value_new_bool(true);
    fl_method_call_respond_success(method_call, result, nullptr);
  }

 private:
  static gboolean OnInitProbeTimeout(gpointer user_data) {
    CmStatusBar* self = static_cast<CmStatusBar*>(user_data);
    self->init_timeout_id_ = 0;
    self->SettleProbe(self->available_);
    return G_SOURCE_REMOVE;
  }

  static void OnSessionBusReady(GObject* /*source*/, GAsyncResult* res,
                                gpointer user_data) {
    g_autoptr(GError) error = nullptr;
    GDBusConnection* conn = g_bus_get_finish(res, &error);
    if (error != nullptr) {
      if (g_error_matches(error, G_IO_ERROR, G_IO_ERROR_CANCELLED)) {
        return;
      }
      CmStatusBar* self = static_cast<CmStatusBar*>(user_data);
      self->SettleProbe(false);
      return;
    }
    CmStatusBar* self = static_cast<CmStatusBar*>(user_data);
    self->InitWithConnection(conn);
  }

  void InitWithConnection(GDBusConnection* conn) {
    connection_ = conn;
    if (sni_node_info_ == nullptr || menu_node_info_ == nullptr) {
      SettleProbe(false);
      return;
    }

    static const GDBusInterfaceVTable kSniVTable = {
        OnSniMethodCall,
        OnSniGetProperty,
        nullptr,
        {0},
    };
    static const GDBusInterfaceVTable kMenuVTable = {
        OnMenuMethodCall,
        OnMenuGetProperty,
        nullptr,
        {0},
    };

    g_autoptr(GError) error = nullptr;
    sni_reg_id_ = g_dbus_connection_register_object(
        connection_, kSniObjectPath, sni_node_info_->interfaces[0], &kSniVTable,
        this, nullptr, &error);
    if (sni_reg_id_ == 0) {
      g_warning("Failed to export StatusNotifierItem: %s",
                error != nullptr ? error->message : "unknown");
      SettleProbe(false);
      return;
    }

    menu_reg_id_ = g_dbus_connection_register_object(
        connection_, kMenuObjectPath, menu_node_info_->interfaces[0],
        &kMenuVTable, this, nullptr, &error);
    if (menu_reg_id_ == 0) {
      g_warning("Failed to export DBusMenu: %s",
                error != nullptr ? error->message : "unknown");
      SettleProbe(false);
      return;
    }

    host_reg_sub_id_ = g_dbus_connection_signal_subscribe(
        connection_, kWatcherBusName, kWatcherInterface,
        "StatusNotifierHostRegistered", kWatcherObjectPath, nullptr,
        G_DBUS_SIGNAL_FLAGS_NONE, OnHostRegisteredSignal, this, nullptr);
    host_unreg_sub_id_ = g_dbus_connection_signal_subscribe(
        connection_, kWatcherBusName, kWatcherInterface,
        "StatusNotifierHostUnregistered", kWatcherObjectPath, nullptr,
        G_DBUS_SIGNAL_FLAGS_NONE, OnHostUnregisteredSignal, this, nullptr);

    watcher_watch_id_ = g_bus_watch_name_on_connection(
        connection_, kWatcherBusName, G_BUS_NAME_WATCHER_FLAGS_NONE,
        OnWatcherAppeared, OnWatcherVanished, this, nullptr);
  }

  static void OnWatcherAppeared(GDBusConnection* /*conn*/,
                                const gchar* /*name*/,
                                const gchar* /*name_owner*/,
                                gpointer user_data) {
    CmStatusBar* self = static_cast<CmStatusBar*>(user_data);
    self->watcher_present_ = true;
    self->QueryHostRegistered();
  }

  static void OnWatcherVanished(GDBusConnection* /*conn*/,
                                const gchar* /*name*/,
                                gpointer user_data) {
    CmStatusBar* self = static_cast<CmStatusBar*>(user_data);
    self->watcher_present_ = false;
    self->UpdateAvailability(false);
    self->SettleProbe(false);
  }

  static void OnHostRegisteredSignal(GDBusConnection* /*conn*/,
                                     const gchar* /*sender*/,
                                     const gchar* /*object_path*/,
                                     const gchar* /*interface_name*/,
                                     const gchar* /*signal_name*/,
                                     GVariant* /*parameters*/,
                                     gpointer user_data) {
    CmStatusBar* self = static_cast<CmStatusBar*>(user_data);
    if (self->watcher_present_) {
      self->RegisterWithWatcher();
    }
  }

  static void OnHostUnregisteredSignal(GDBusConnection* /*conn*/,
                                       const gchar* /*sender*/,
                                       const gchar* /*object_path*/,
                                       const gchar* /*interface_name*/,
                                       const gchar* /*signal_name*/,
                                       GVariant* /*parameters*/,
                                       gpointer user_data) {
    CmStatusBar* self = static_cast<CmStatusBar*>(user_data);
    self->QueryHostRegistered();
  }

  void QueryHostRegistered() {
    if (connection_ == nullptr || destroyed_) return;
    g_dbus_connection_call(
        connection_, kWatcherBusName, kWatcherObjectPath,
        "org.freedesktop.DBus.Properties", "Get",
        g_variant_new("(ss)", kWatcherInterface,
                      "IsStatusNotifierHostRegistered"),
        G_VARIANT_TYPE("(v)"), G_DBUS_CALL_FLAGS_NONE, 1000, cancellable_,
        OnHostRegisteredPropReply, this);
  }

  static void OnHostRegisteredPropReply(GObject* source, GAsyncResult* res,
                                        gpointer user_data) {
    g_autoptr(GError) error = nullptr;
    g_autoptr(GVariant) reply = g_dbus_connection_call_finish(
        G_DBUS_CONNECTION(source), res, &error);
    if (error != nullptr) {
      if (g_error_matches(error, G_IO_ERROR, G_IO_ERROR_CANCELLED)) return;
      CmStatusBar* self = static_cast<CmStatusBar*>(user_data);
      self->UpdateAvailability(false);
      self->SettleProbe(false);
      return;
    }
    CmStatusBar* self = static_cast<CmStatusBar*>(user_data);
    gboolean host_registered = FALSE;
    if (reply != nullptr) {
      g_autoptr(GVariant) inner = nullptr;
      g_variant_get(reply, "(v)", &inner);
      if (inner != nullptr &&
          g_variant_is_of_type(inner, G_VARIANT_TYPE_BOOLEAN)) {
        host_registered = g_variant_get_boolean(inner);
      }
    }
    if (host_registered) {
      self->RegisterWithWatcher();
    } else {
      self->UpdateAvailability(false);
      self->SettleProbe(false);
    }
  }

  void RegisterWithWatcher() {
    if (connection_ == nullptr || destroyed_) return;
    g_dbus_connection_call(
        connection_, kWatcherBusName, kWatcherObjectPath, kWatcherInterface,
        "RegisterStatusNotifierItem", g_variant_new("(s)", kSniObjectPath),
        nullptr, G_DBUS_CALL_FLAGS_NONE, 1000, cancellable_,
        OnRegisterItemReply, this);
  }

  static void OnRegisterItemReply(GObject* source, GAsyncResult* res,
                                  gpointer user_data) {
    g_autoptr(GError) error = nullptr;
    g_autoptr(GVariant) reply = g_dbus_connection_call_finish(
        G_DBUS_CONNECTION(source), res, &error);
    if (error != nullptr) {
      if (g_error_matches(error, G_IO_ERROR, G_IO_ERROR_CANCELLED)) return;
      CmStatusBar* self = static_cast<CmStatusBar*>(user_data);
      self->UpdateAvailability(false);
      self->SettleProbe(false);
      return;
    }
    CmStatusBar* self = static_cast<CmStatusBar*>(user_data);
    self->UpdateAvailability(true);
    self->SettleProbe(true);
    if (self->visible_) {
      self->EmitSniNewIcon();
      self->EmitSniNewLabel();
      self->EmitMenuLayoutUpdated();
      self->EmitSniStatus("Active");
    }
  }

  void SettleProbe(bool available) {
    probe_settled_ = true;
    if (init_timeout_id_ != 0) {
      g_source_remove(init_timeout_id_);
      init_timeout_id_ = 0;
    }
    ResolvePendingInitCalls(available);
  }

  void ResolvePendingInitCalls(bool available) {
    if (pending_init_calls_.empty()) return;
    std::vector<FlMethodCall*> calls;
    calls.swap(pending_init_calls_);
    for (FlMethodCall* call : calls) {
      g_autoptr(FlValue) result = fl_value_new_bool(available);
      fl_method_call_respond_success(call, result, nullptr);
      g_object_unref(call);
    }
  }

  void UpdateAvailability(bool next_available) {
    const bool changed = next_available != available_;
    available_ = next_available;
    if (changed && !destroyed_ && host_channel_ != nullptr) {
      g_autoptr(FlValue) arg = fl_value_new_bool(available_);
      fl_method_channel_invoke_method(host_channel_,
                                      "onCmStatusBarAvailabilityChanged", arg,
                                      nullptr, nullptr, nullptr);
    }
  }

  void NotifyAction(const std::string& action) {
    if (destroyed_ || host_channel_ == nullptr || action.empty()) return;
    g_autoptr(FlValue) args = fl_value_new_map();
    fl_value_set_string_take(args, "action",
                             fl_value_new_string(action.c_str()));
    fl_method_channel_invoke_method(host_channel_, "onCmStatusBarAction", args,
                                    nullptr, nullptr, nullptr);
  }

  void EmitSniNewIcon() {
    if (connection_ == nullptr || sni_reg_id_ == 0) return;
    g_dbus_connection_emit_signal(connection_, nullptr, kSniObjectPath,
                                  kSniInterface, "NewIcon", nullptr, nullptr);
  }

  void EmitSniStatus(const char* status) {
    if (connection_ == nullptr || sni_reg_id_ == 0) return;
    g_dbus_connection_emit_signal(connection_, nullptr, kSniObjectPath,
                                  kSniInterface, "NewStatus",
                                  g_variant_new("(s)", status), nullptr);
  }

  void EmitSniNewLabel() {
    if (connection_ == nullptr || sni_reg_id_ == 0) return;
    g_dbus_connection_emit_signal(connection_, nullptr, kSniObjectPath,
                                  kSniInterface, "XAyatanaNewLabel",
                                  g_variant_new("(ss)", label_.c_str(), ""),
                                  nullptr);
  }

  void EmitMenuLayoutUpdated() {
    if (connection_ == nullptr || menu_reg_id_ == 0) return;
    g_dbus_connection_emit_signal(
        connection_, nullptr, kMenuObjectPath, kMenuInterface, "LayoutUpdated",
        g_variant_new("(ui)", menu_revision_, static_cast<gint32>(0)), nullptr);
  }

  static void OnSniMethodCall(GDBusConnection* /*conn*/,
                              const gchar* /*sender*/,
                              const gchar* /*object_path*/,
                              const gchar* /*interface_name*/,
                              const gchar* method_name,
                              GVariant* /*parameters*/,
                              GDBusMethodInvocation* invocation,
                              gpointer user_data) {
    CmStatusBar* self = static_cast<CmStatusBar*>(user_data);
    if (strcmp(method_name, "SecondaryActivate") == 0 ||
        strcmp(method_name, "XAyatanaSecondaryActivate") == 0) {
      self->NotifyAction("toggle_card");
      g_dbus_method_invocation_return_value(invocation, nullptr);
      return;
    }
    if (strcmp(method_name, "ContextMenu") == 0 ||
        strcmp(method_name, "Scroll") == 0 ||
        strcmp(method_name, "ProvideXdgActivationToken") == 0) {
      g_dbus_method_invocation_return_value(invocation, nullptr);
      return;
    }
    g_dbus_method_invocation_return_error(
        invocation, G_DBUS_ERROR, G_DBUS_ERROR_UNKNOWN_METHOD,
        "Unknown method %s", method_name);
  }

  static GVariant* OnSniGetProperty(GDBusConnection* /*conn*/,
                                    const gchar* /*sender*/,
                                    const gchar* /*object_path*/,
                                    const gchar* /*interface_name*/,
                                    const gchar* property_name,
                                    GError** /*error*/, gpointer user_data) {
    CmStatusBar* self = static_cast<CmStatusBar*>(user_data);
    if (strcmp(property_name, "Category") == 0) {
      return g_variant_ref_sink(g_variant_new_string("ApplicationStatus"));
    }
    if (strcmp(property_name, "Id") == 0) {
      return g_variant_ref_sink(g_variant_new_string("rustdesk-cm"));
    }
    if (strcmp(property_name, "Title") == 0) {
      return g_variant_ref_sink(g_variant_new_string("RustDesk"));
    }
    if (strcmp(property_name, "Status") == 0) {
      return g_variant_ref_sink(
          g_variant_new_string(self->visible_ ? "Active" : "Passive"));
    }
    if (strcmp(property_name, "WindowId") == 0) {
      return g_variant_ref_sink(g_variant_new_int32(0));
    }
    if (strcmp(property_name, "IconThemePath") == 0 ||
        strcmp(property_name, "IconName") == 0 ||
        strcmp(property_name, "OverlayIconName") == 0 ||
        strcmp(property_name, "AttentionIconName") == 0 ||
        strcmp(property_name, "AttentionMovieName") == 0 ||
        strcmp(property_name, "XAyatanaLabelGuide") == 0) {
      return g_variant_ref_sink(g_variant_new_string(""));
    }
    if (strcmp(property_name, "Menu") == 0) {
      return g_variant_ref_sink(g_variant_new_object_path(kMenuObjectPath));
    }
    if (strcmp(property_name, "ItemIsMenu") == 0) {
      return g_variant_ref_sink(g_variant_new_boolean(TRUE));
    }
    if (strcmp(property_name, "IconPixmap") == 0) {
      const int idx = static_cast<int>(self->icon_kind_);
      if (idx >= 0 && idx < 5 && self->icon_pixmaps_[idx] != nullptr) {
        return g_variant_ref(self->icon_pixmaps_[idx]);
      }
      GVariantBuilder empty;
      g_variant_builder_init(&empty, G_VARIANT_TYPE("a(iiay)"));
      return g_variant_ref_sink(g_variant_builder_end(&empty));
    }
    if (strcmp(property_name, "OverlayIconPixmap") == 0 ||
        strcmp(property_name, "AttentionIconPixmap") == 0) {
      GVariantBuilder empty;
      g_variant_builder_init(&empty, G_VARIANT_TYPE("a(iiay)"));
      return g_variant_ref_sink(g_variant_builder_end(&empty));
    }
    if (strcmp(property_name, "XAyatanaLabel") == 0) {
      return g_variant_ref_sink(g_variant_new_string(self->label_.c_str()));
    }
    if (strcmp(property_name, "IconAccessibleDesc") == 0) {
      std::string desc = self->label_.empty() ? "RustDesk"
                                              : ("RustDesk: " + self->label_);
      return g_variant_ref_sink(g_variant_new_string(desc.c_str()));
    }
    return nullptr;
  }

  static void OnMenuMethodCall(GDBusConnection* /*conn*/,
                               const gchar* /*sender*/,
                               const gchar* /*object_path*/,
                               const gchar* /*interface_name*/,
                               const gchar* method_name, GVariant* parameters,
                               GDBusMethodInvocation* invocation,
                               gpointer user_data) {
    CmStatusBar* self = static_cast<CmStatusBar*>(user_data);

    if (strcmp(method_name, "GetLayout") == 0) {
      gint32 parent_id = 0;
      gint32 recursion_depth = -1;
      g_autoptr(GVariant) prop_names = nullptr;
      g_variant_get(parameters, "(ii@as)", &parent_id, &recursion_depth,
                    &prop_names);
      const MenuNode* node = FindMenuNode(self->root_menu_, parent_id);
      MenuNode fallback;
      fallback.id = parent_id;
      const MenuNode& target = node != nullptr ? *node : fallback;
      GVariant* ret_items[2] = {
          g_variant_new_uint32(self->menu_revision_),
          BuildLayoutTuple(target, recursion_depth),
      };
      g_dbus_method_invocation_return_value(invocation,
                                            g_variant_new_tuple(ret_items, 2));
      return;
    }

    if (strcmp(method_name, "GetGroupProperties") == 0) {
      g_autoptr(GVariant) ids_var = nullptr;
      g_autoptr(GVariant) prop_names = nullptr;
      g_variant_get(parameters, "(@ai@as)", &ids_var, &prop_names);
      GVariantBuilder result;
      g_variant_builder_init(&result, G_VARIANT_TYPE("a(ia{sv})"));
      GVariantIter iter;
      g_variant_iter_init(&iter, ids_var);
      gint32 id = 0;
      while (g_variant_iter_next(&iter, "i", &id)) {
        const MenuNode* node = FindMenuNode(self->root_menu_, id);
        if (node != nullptr) {
          GVariant* pair[2] = {
              g_variant_new_int32(id),
              BuildNodePropsVariant(*node),
          };
          g_variant_builder_add_value(&result, g_variant_new_tuple(pair, 2));
        }
      }
      GVariant* out_tuple[1] = {g_variant_builder_end(&result)};
      g_dbus_method_invocation_return_value(invocation,
                                            g_variant_new_tuple(out_tuple, 1));
      return;
    }

    if (strcmp(method_name, "GetProperty") == 0) {
      gint32 id = 0;
      const gchar* name = nullptr;
      g_variant_get(parameters, "(i&s)", &id, &name);
      const MenuNode* node = FindMenuNode(self->root_menu_, id);
      GVariant* val =
          node != nullptr ? BuildSinglePropertyValue(*node, name) : nullptr;
      if (val == nullptr) {
        g_dbus_method_invocation_return_error(
            invocation, G_DBUS_ERROR, G_DBUS_ERROR_INVALID_ARGS,
            "Property %s not found on menu item %d", name ? name : "", id);
        return;
      }
      GVariant* boxed = g_variant_new_variant(val);
      GVariant* out_tuple[1] = {boxed};
      g_dbus_method_invocation_return_value(invocation,
                                            g_variant_new_tuple(out_tuple, 1));
      return;
    }

    if (strcmp(method_name, "Event") == 0) {
      gint32 id = 0;
      const gchar* event_id = nullptr;
      g_autoptr(GVariant) data = nullptr;
      guint32 timestamp = 0;
      g_variant_get(parameters, "(i&svu)", &id, &event_id, &data, &timestamp);
      if (event_id != nullptr && strcmp(event_id, "clicked") == 0) {
        auto it = self->action_by_id_.find(id);
        if (it != self->action_by_id_.end()) {
          self->NotifyAction(it->second);
        }
      }
      g_dbus_method_invocation_return_value(invocation, nullptr);
      return;
    }

    if (strcmp(method_name, "EventGroup") == 0) {
      g_autoptr(GVariant) events = nullptr;
      g_variant_get(parameters, "(@a(isvu))", &events);
      GVariantIter iter;
      g_variant_iter_init(&iter, events);
      gint32 id = 0;
      const gchar* event_id = nullptr;
      GVariant* data = nullptr;
      guint32 timestamp = 0;
      while (g_variant_iter_next(&iter, "(i&svu)", &id, &event_id, &data,
                                 &timestamp)) {
        if (data != nullptr) g_variant_unref(data);
        if (event_id != nullptr && strcmp(event_id, "clicked") == 0) {
          auto it = self->action_by_id_.find(id);
          if (it != self->action_by_id_.end()) {
            self->NotifyAction(it->second);
          }
        }
      }
      GVariantBuilder errs;
      g_variant_builder_init(&errs, G_VARIANT_TYPE("ai"));
      GVariant* out_tuple[1] = {g_variant_builder_end(&errs)};
      g_dbus_method_invocation_return_value(invocation,
                                            g_variant_new_tuple(out_tuple, 1));
      return;
    }

    if (strcmp(method_name, "AboutToShow") == 0) {
      g_dbus_method_invocation_return_value(invocation,
                                            g_variant_new("(b)", FALSE));
      return;
    }

    if (strcmp(method_name, "AboutToShowGroup") == 0) {
      GVariantBuilder updated;
      GVariantBuilder errs;
      g_variant_builder_init(&updated, G_VARIANT_TYPE("ai"));
      g_variant_builder_init(&errs, G_VARIANT_TYPE("ai"));
      GVariant* out_tuple[2] = {
          g_variant_builder_end(&updated),
          g_variant_builder_end(&errs),
      };
      g_dbus_method_invocation_return_value(invocation,
                                            g_variant_new_tuple(out_tuple, 2));
      return;
    }

    g_dbus_method_invocation_return_error(
        invocation, G_DBUS_ERROR, G_DBUS_ERROR_UNKNOWN_METHOD,
        "Unknown DBusMenu method %s", method_name);
  }

  static GVariant* OnMenuGetProperty(GDBusConnection* /*conn*/,
                                     const gchar* /*sender*/,
                                     const gchar* /*object_path*/,
                                     const gchar* /*interface_name*/,
                                     const gchar* property_name,
                                     GError** /*error*/,
                                     gpointer /*user_data*/) {
    if (strcmp(property_name, "Version") == 0) {
      return g_variant_ref_sink(g_variant_new_uint32(3));
    }
    if (strcmp(property_name, "TextDirection") == 0) {
      return g_variant_ref_sink(g_variant_new_string("ltr"));
    }
    if (strcmp(property_name, "Status") == 0) {
      return g_variant_ref_sink(g_variant_new_string("normal"));
    }
    if (strcmp(property_name, "IconThemePath") == 0) {
      GVariantBuilder empty;
      g_variant_builder_init(&empty, G_VARIANT_TYPE("as"));
      return g_variant_ref_sink(g_variant_builder_end(&empty));
    }
    return nullptr;
  }

  FlMethodChannel* host_channel_ = nullptr;
  GCancellable* cancellable_ = nullptr;
  GDBusConnection* connection_ = nullptr;
  GDBusNodeInfo* sni_node_info_ = nullptr;
  GDBusNodeInfo* menu_node_info_ = nullptr;
  guint sni_reg_id_ = 0;
  guint menu_reg_id_ = 0;
  guint watcher_watch_id_ = 0;
  guint host_reg_sub_id_ = 0;
  guint host_unreg_sub_id_ = 0;
  guint init_timeout_id_ = 0;

  bool destroyed_ = false;
  bool watcher_present_ = false;
  bool available_ = false;
  bool probe_settled_ = false;

  bool visible_ = false;
  IconKind icon_kind_ = IconKind::kConnected;
  std::string label_;
  MenuNode root_menu_;
  std::map<int32_t, std::string> action_by_id_;
  guint32 menu_revision_ = 1;
  GVariant* icon_pixmaps_[5] = {nullptr, nullptr, nullptr, nullptr, nullptr};

  std::vector<FlMethodCall*> pending_init_calls_;
};

CmStatusBar* cm_status_bar_new(FlMethodChannel* host_channel) {
  return new CmStatusBar(host_channel);
}

void cm_status_bar_destroy(CmStatusBar* bar) { delete bar; }

void cm_status_bar_handle_init(CmStatusBar* bar, FlMethodCall* method_call) {
  if (bar == nullptr) {
    g_autoptr(FlValue) result = fl_value_new_bool(false);
    fl_method_call_respond_success(method_call, result, nullptr);
    return;
  }
  bar->HandleInit(method_call);
}

void cm_status_bar_handle_update(CmStatusBar* bar, FlMethodCall* method_call) {
  if (bar == nullptr) {
    g_autoptr(FlValue) result = fl_value_new_bool(false);
    fl_method_call_respond_success(method_call, result, nullptr);
    return;
  }
  bar->HandleUpdate(method_call);
}

void cm_status_bar_handle_clear(CmStatusBar* bar, FlMethodCall* method_call) {
  if (bar == nullptr) {
    g_autoptr(FlValue) result = fl_value_new_bool(true);
    fl_method_call_respond_success(method_call, result, nullptr);
    return;
  }
  bar->HandleClear(method_call);
}
