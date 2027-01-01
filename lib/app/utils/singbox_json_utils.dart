// Import an external sing-box JSON config into the internal model.
import 'package:karing/app/runtime/return_result.dart';
import 'package:karing/app/utils/proxy_conf_utils.dart';

class SingboxJsonUtils {
  /// Convert [content] (sing-box JSON) into [item].servers (and
  /// [diversionGroupItem] groups / [ruleSetItems] when given).
  /// Unsupported outbounds are collected in [eu] and skipped; when no
  /// usable server remains the returned result carries an error.
  static ReturnResult<ServerConfigGroupItem> tryConvert(
    String content,
    ServerConfigGroupItem item,
    List<ServerDiversionGroupRuleSetItem> ruleSetItems,
    ServerDiversionGroupItem? diversionGroupItem,
    TransExceptionAndUnsupport eu,
  ) {
    try {
      final result = ProxyConfUtils.parseContent(
        content,
        hint: SubscriptionLinkType.singbox,
        groupid: item.groupid,
      );
      item.servers = result.servers;
      item.type = SubscriptionLinkType.singbox;
      if (result.urltests.isNotEmpty) {
        item.urltests = result.urltests;
      }
      if (result.outboundDns.isNotEmpty) {
        item.outboundDns = result.outboundDns;
      }
      for (final ruleset in result.ruleSetItems) {
        if (!ruleSetItems.contains(ruleset)) ruleSetItems.add(ruleset);
      }
      if (diversionGroupItem != null) {
        diversionGroupItem.groups = result.diversionGroups;
      }
      eu.exceptions.addAll(result.issues.exceptions);
      eu.unsupported.addAll(result.issues.unsupported);
      return ReturnResult(data: item);
    } on FormatException catch (e) {
      eu.addException(e.message);
      return ReturnResult(error: ReturnResultError(e.message));
    } catch (e) {
      eu.addException(e.toString());
      return ReturnResult(error: ReturnResultError(e.toString()));
    }
  }
}
