idf_component_register(SRCS "console.c"
                       PRIV_REQUIRES bt nvs_flash esp_driver_uart esp_driver_gpio)
# idf.py -DLINKED_GPIO=17 build, for a ULX3S v3.0.x (console.c).
if(DEFINED LINKED_GPIO)
  target_compile_definitions(${COMPONENT_LIB} PRIVATE LINKED_GPIO=${LINKED_GPIO})
endif()
