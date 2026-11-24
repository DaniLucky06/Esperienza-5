%  [t, V] = get_keithley_6500(filename, varargin)
%
%  estrarre dati (t,V) dal file [filename '.csv'] prodotto dal Keithley DMM6500 
%
%  Esempio
%  [t, V] = get_keithley_6500('test_0');
%
%  opzione 'nopl' spegne grafico
%
%  M Hueller and WJ Weber 2025


function [t, V] = get_keithley_6500(filename, varargin)

  % Options
  plt = true;


  if length(varargin)>0
      for jj=1:length(varargin)
          if strcmp(varargin{jj},'nopl')
              plt = false;
          end
      end
  end
  
  
  %% Set up the Import Options and import the data
  opts = delimitedTextImportOptions("NumVariables", 19);

  % Specify range and delimiter
  opts.DataLines = [10, Inf];
  opts.Delimiter = ",";

  % Specify column names and types
  opts.VariableNames = ["Index", "Reading", "Unit", "RangeDigits", "DispDigits", "Math", "StartGroup", "Limit1High", "Limit1Low", "Limit2High", "Limit2Low", "Terminal", "Questionable", "Origin", "Date", "Time", "FractionalSeconds", "Channel", "CHLabel"];
  opts.VariableTypes = ["double", "double", "categorical", "double", "double", "categorical", "categorical", "categorical", "categorical", "categorical", "categorical", "categorical", "categorical", "categorical", "datetime", "datetime", "double", "categorical", "string"];

  % Specify file level properties
  opts.ExtraColumnsRule = "ignore";
  opts.EmptyLineRule = "read";

  % Specify variable properties
  opts = setvaropts(opts, "CHLabel", "WhitespaceRule", "preserve");
  opts = setvaropts(opts, ["Unit", "Math", "StartGroup", "Limit1High", "Limit1Low", "Limit2High", "Limit2Low", "Terminal", "Questionable", "Origin", "Channel", "CHLabel"], "EmptyFieldRule", "auto");
  opts = setvaropts(opts, "Date", "InputFormat", "MM/dd/yyyy");
  opts = setvaropts(opts, "Time", "InputFormat", "HH:mm:ss");

  % Import the data
  tbl = readtable([filename '.csv'], opts);

  %% Convert to output type
  V = tbl.Reading;
  Unit = tbl.Unit;
  Date = tbl.Date;
  Time = tbl.Time;
  FractionalSeconds = tbl.FractionalSeconds;

  %% Clear temporary variables
  clear opts tbl

  %% Convert into seconds
  utc = ...
    convertTo(Date, 'posixtime') + ...
    convertTo(Time, 'posixtime');
  t = utc - utc(1) + FractionalSeconds;

  %% Clear outliers
  t = t(abs(V) < 1e+4);
  V = V(abs(V) < 1e+4);

  if plt
    % Prepare a plot
    figure
    plot(t, V)
    hold on
    grid on
    xlabel('t (s)')
    ylabel('V (V)')
%    title("Keithley DMM6500")
  end

end
