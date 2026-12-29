//
// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
//
// AGENT-PLATFORM (1.0.5, Brief 0088): ways of writing phone numbers, with the E.164 Google's libphonenumber gives each by
// Android's rule (`AndroidPhoneNumberNormalizer`): region, tab, the number as written, tab, the E.164 or nothing. The
// numbers are the library's own examples and changes of them; the seed is fixed, so one version always gives the same list.
//
import com.google.i18n.phonenumbers.*;
import com.google.i18n.phonenumbers.PhoneNumberUtil.*;
import java.util.*;
public class Cases {
  static PhoneNumberUtil u = PhoneNumberUtil.getInstance();
  static String e164(String raw, String region){ try { var n=u.parse(raw, region); return u.isValidNumber(n)?u.format(n,PhoneNumberFormat.E164):""; } catch(Exception e){ return ""; } }
  public static void main(String[] a){
    var out=new StringBuilder(); var rnd=new Random(7); var seen=new HashSet<String>();
    for (String r: new TreeSet<>(u.getSupportedRegions())) for (PhoneNumberType t: new PhoneNumberType[]{PhoneNumberType.MOBILE,PhoneNumberType.FIXED_LINE}) {
      var n=u.getExampleNumberForType(r,t); if(n==null) continue;
      String nsn=u.getNationalSignificantNumber(n); int cc=n.getCountryCode();
      String[] forms={u.format(n,PhoneNumberFormat.E164),u.format(n,PhoneNumberFormat.INTERNATIONAL),u.format(n,PhoneNumberFormat.NATIONAL),"00"+cc+nsn,"+"+cc+" (0)"+nsn,"+"+cc+"0"+nsn,nsn,"0"+nsn,""+cc+nsn,"+"+cc+nsn+"1","+"+cc+nsn.substring(1),u.format(n,PhoneNumberFormat.NATIONAL)+" ext. 12",u.formatInOriginalFormat(n,r), u.formatOutOfCountryCallingNumber(n,"UA"), "\u202a"+u.format(n,PhoneNumberFormat.INTERNATIONAL)+"\u202c", u.format(n,PhoneNumberFormat.INTERNATIONAL).replace(' ','\u00a0'), u.formatNumberForMobileDialing(n,r,true)};
      var more=new ArrayList<String>(Arrays.asList(forms)); String all=""+cc+nsn;
      for(int k=1;k<=4&&k+3<all.length();k++){ more.add("+"+all.substring(0,k)+" ("+all.substring(k,k+3)+") "+all.substring(k+3)); more.add("+"+all.substring(0,k)+"("+all.substring(k,k+3)+")"+all.substring(k+3)); more.add("+"+all.substring(0,k)+"-"+all.substring(k,k+3)+"."+all.substring(k+3)); }
      more.add("+"+cc+" "+nsn.substring(0,2)+"/"+nsn.substring(2)); more.add("+"+cc+"."+nsn.substring(0,2)+"."+nsn.substring(2)); more.add("(+"+cc+") "+nsn); more.add("+("+cc+") "+nsn); more.add("+"+cc+nsn+"x12"); more.add("+"+cc+" "+nsn+",,12"); more.add("+"+cc+" "+nsn+";ext=12"); more.add("+"+cc+"\u2011"+nsn); more.add("+"+cc+"\u2013"+nsn); more.add("+"+cc+" [0]"+nsn); more.add("mob "+cc+nsn); more.add("+"+cc+" "+nsn+" (work)"); more.add("+"+cc+" "+nsn+"#");
      for (String f: more) for (String reg: new String[]{r,"UA","US",null}) { String k=(reg==null?"-":reg)+"\t"+f; if(seen.add(k)) out.append(k).append('\t').append(e164(f,reg)).append('\n'); }
      for(int i=0;i<12;i++){ int len=nsn.length(); var sb=new StringBuilder(nsn); for(int j=2;j<len;j++) sb.setCharAt(j,(char)('0'+rnd.nextInt(10))); String f=(i%2==0)?"+"+cc+sb:u.format(new Phonenumber.PhoneNumber().setCountryCode(cc).setNationalNumber(Long.parseLong(sb.toString())).setItalianLeadingZero(sb.charAt(0)=='0'),PhoneNumberFormat.NATIONAL); String k=r+"\t"+f; if(seen.add(k)) out.append(k).append('\t').append(e164(f,r)).append('\n'); }
    }
    for (String f: new String[]{"12",""," ","not a number","*100#","+999 123 456 789","+38 0 50 123 45 67","8 (912) 345-67-89","89123456789","+7 912 345 67 89","011 15 2345-6789","+54 11 15 2345 6789","+54 9 11 2345 6789","+650 253 0000","1-800-FLOWERS","tel:+380501234567","+380501234567,,123","044 123 45 67 / 050 123 45 67","+52 1 55 1234 5678","044 55 1234 5678","+39 06 698 12345","101","050-123","++380501234567"})
      for (String reg: new String[]{"UA","RU","US","AR","MX","IT",null}) out.append(reg==null?"-":reg).append('\t').append(f).append('\t').append(e164(f,reg)).append('\n');
    for (String f: new String[]{"\uFF0B380501234567","+\u0663\u0668\u0660\u0665\u0660\u0661\u0662\u0663\u0664\u0665\u0666\u0667","\u0660\u0665\u0660\u0661\u0662\u0663\u0664\u0665\u0666\u0667","+380 50 123 45 67 ext. 12"})
      out.append("UA\t").append(f).append('\t').append(e164(f,"UA")).append('\n');
    new java.io.PrintStream(System.out, true, java.nio.charset.StandardCharsets.UTF_8).print(out);
  }
}
