# The printer on the home network of homelinux and rpizh.
{
  my.printing = {
    enable = true;
    default = "Samsung-M283x";
    printers.Samsung-M283x = {
      description = "Samsung M283x";
      uri = "socket://10.3.3.11:9100";
      model = "pxlmono.ppd";
      options.PageSize = "A4";
    };
  };
}
