#ifndef FLUTTER_CM_STATUS_BAR_H_
#define FLUTTER_CM_STATUS_BAR_H_

#include <flutter_linux/flutter_linux.h>

class CmStatusBar;

CmStatusBar* cm_status_bar_new(FlMethodChannel* host_channel);
void cm_status_bar_destroy(CmStatusBar* bar);

void cm_status_bar_handle_init(CmStatusBar* bar, FlMethodCall* method_call);
void cm_status_bar_handle_update(CmStatusBar* bar, FlMethodCall* method_call);
void cm_status_bar_handle_clear(CmStatusBar* bar, FlMethodCall* method_call);

#endif  // FLUTTER_CM_STATUS_BAR_H_
