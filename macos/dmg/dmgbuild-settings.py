"""dmgbuild settings for Shoe's drag-and-drop macOS installer."""

import os

app = defines['app']
background = defines['background']
app_name = os.path.basename(app)

format = 'UDZO'
filesystem = 'HFS+'

files = [app]
symlinks = {'Applications': '/Applications'}

badge_icon = os.path.join(app, 'Contents', 'Resources', 'shoe.icns')
if os.path.isfile(badge_icon):
    icon = badge_icon

window_rect = ((180, 140), (640, 400))
default_view = 'icon-view'
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
sidebar_width = 0

icon_size = 104
text_size = 12
arrange_by = None
grid_offset = (0, 0)
grid_spacing = 100
scroll_position = (0, 0)
label_pos = 'bottom'

icon_locations = {
    app_name: (186, 152),
    'Applications': (454, 152),
}

include_icon_view_settings = True
include_list_view_settings = False
