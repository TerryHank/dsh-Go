# Keep adaptations local to this build, including when the pub cache is shared.
get_target_property(TRAY_DIR tray_manager_plugin SOURCE_DIR)
file(READ "${TRAY_DIR}/tray_manager_plugin.cc" TRAY_SOURCE)
string(REGEX REPLACE "app_indicator_new\\(id, icon_path,[ \n]+APP_INDICATOR_CATEGORY_APPLICATION_STATUS\\)"
  "static_cast<AppIndicator*>(g_object_new(app_indicator_get_type(), \"id\", id, \"icon-name\", icon_path, \"category\", \"ApplicationStatus\", nullptr))"
  TRAY_SOURCE "${TRAY_SOURCE}")
file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/phone_tray.cc" "${TRAY_SOURCE}")
set_property(TARGET tray_manager_plugin PROPERTY SOURCES "${CMAKE_CURRENT_BINARY_DIR}/phone_tray.cc")
target_include_directories(tray_manager_plugin PRIVATE "${TRAY_DIR}")

# A fresh account has nothing to read. Ask Secret Service only for matching item
# metadata, including locked entries. Existing entries still use the upstream
# unlock path and storage API. Errors must never be treated as an empty account.
get_target_property(STORE_DIR flutter_secure_storage_linux_plugin SOURCE_DIR)
set(STORE_COPY "${CMAKE_CURRENT_BINARY_DIR}/phone-secret")
file(COPY "${STORE_DIR}/include" "${STORE_DIR}/flutter_secure_storage_linux_plugin.cc"
     DESTINATION "${STORE_COPY}")
file(READ "${STORE_DIR}/include/Secret.hpp" STORE_HEADER)
set(PHONE_LOOKUP [=[
    g_autoptr(GError) lookupError = nullptr;
    GList *items = secret_service_search_sync(
        service, &the_schema, m_attributes.getGHashTable(),
        SECRET_SEARCH_NONE, nullptr, &lookupError);
    const bool found = items != nullptr;
    g_list_free_full(items, g_object_unref);
    if (!found || lookupError) {
      g_object_unref(collection);
      g_object_unref(service);
      if (lookupError) {
        throw LibsecretError("secret_service_search_sync", lookupError);
      }
      return false;
    }
]=])
string(REPLACE "    GList *to_unlock =" "${PHONE_LOOKUP}\n    GList *to_unlock =" STORE_HEADER "${STORE_HEADER}")
file(WRITE "${STORE_COPY}/include/Secret.hpp" "${STORE_HEADER}")
set_property(TARGET flutter_secure_storage_linux_plugin PROPERTY SOURCES
    "${STORE_COPY}/flutter_secure_storage_linux_plugin.cc")
