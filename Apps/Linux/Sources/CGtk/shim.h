#include <gtk/gtk.h>

// GTK functions that take a format and arguments, which Swift cannot call,
// and casts GTK writes as macros.

static inline GtkAlertDialog *cgtk_alert_dialog_new(const char *message) {
    return gtk_alert_dialog_new("%s", message);
}

static inline GtkWidget *cgtk_widget(gpointer object) { return GTK_WIDGET(object); }
static inline GtkWindow *cgtk_window(gpointer object) { return GTK_WINDOW(object); }
static inline GtkBox *cgtk_box(gpointer object) { return GTK_BOX(object); }
static inline GtkEditable *cgtk_editable(gpointer object) { return GTK_EDITABLE(object); }
static inline GtkDrawingArea *cgtk_drawing_area(gpointer object) { return GTK_DRAWING_AREA(object); }
static inline GtkEventController *cgtk_event_controller(gpointer object) { return GTK_EVENT_CONTROLLER(object); }
static inline GtkGestureSingle *cgtk_gesture_single(gpointer object) { return GTK_GESTURE_SINGLE(object); }
static inline GtkGrid *cgtk_grid(gpointer object) { return GTK_GRID(object); }
static inline GtkEntry *cgtk_entry(gpointer object) { return GTK_ENTRY(object); }
static inline GtkCheckButton *cgtk_check_button(gpointer object) { return GTK_CHECK_BUTTON(object); }
static inline GtkLabel *cgtk_label(gpointer object) { return GTK_LABEL(object); }
static inline GtkButton *cgtk_button(gpointer object) { return GTK_BUTTON(object); }
static inline GtkDropDown *cgtk_drop_down(gpointer object) { return GTK_DROP_DOWN(object); }
static inline GtkOverlay *cgtk_overlay(gpointer object) { return GTK_OVERLAY(object); }
static inline GApplication *cgtk_application(gpointer object) { return G_APPLICATION(object); }
static inline GdkTexture *cgtk_texture(gpointer object) { return GDK_TEXTURE(object); }

// The simple interface of PulseAudio, which PipeWire has too: its types, and
// the calls that are used of it. They are looked up when there is sound to
// play, and not linked, so that the app starts where there is no such thing.

typedef struct cpulse_simple cpulse_simple;

typedef struct {
    int format;
    uint32_t rate;
    uint8_t channels;
} cpulse_sample_spec;

typedef struct {
    uint32_t maxlength;
    uint32_t tlength;
    uint32_t prebuf;
    uint32_t minreq;
    uint32_t fragsize;
} cpulse_buffer_attr;

typedef cpulse_simple *(*cpulse_new)(
    const char *server, const char *name, int direction, const char *device, const char *stream_name,
    const cpulse_sample_spec *spec, const void *map, const cpulse_buffer_attr *attributes, int *error);
typedef void (*cpulse_free)(cpulse_simple *stream);
typedef int (*cpulse_write)(cpulse_simple *stream, const void *data, size_t bytes, int *error);
typedef int (*cpulse_read)(cpulse_simple *stream, void *data, size_t bytes, int *error);
typedef uint64_t (*cpulse_get_latency)(cpulse_simple *stream, int *error);
