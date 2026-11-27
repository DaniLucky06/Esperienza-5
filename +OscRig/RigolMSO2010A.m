classdef RigolMSO2010A < handle
    %RIGOLMSO2010A Remote control of a Rigol MSO2000A/DS2000A over raw TCP.
    %
    % 2024 by S.B. of SF. after to many handmade measurements
    % 2026 acquisition modes completed against the MSO2000A/DS2000A
    %      Programming Guide (PGA18106-1110), section ":WAVeform Commands".
    %
    % ---------------------------------------------------------------------
    % THE THREE WAYS OF READING A WAVEFORM (manual p. 2-364 .. 2-366)
    % ---------------------------------------------------------------------
    %  1) SCREEN  (:WAV:MODE NORM) - the 1400 points drawn on the screen.
    %     Works while the scope is running.  -> get_wav / get_wavScreen
    %
    %  2) MEMORY, CONTINUOUS READING (:WAV:MODE RAW, "Mode 1")   <- DEFAULT
    %     The scope must be STOPped. You set :WAV:STAR/:WAV:STOP once, then
    %     :WAV:RES, :WAV:BEG and keep calling :WAV:DATA? while :WAV:STAT?
    %     answers READ,n; when it answers IDLE,n you do the last read and
    %     :WAV:END.
    %     -> get_wavMemory(...,'method','CONT')   / get_wavCont
    %
    %  3) MEMORY, BLOCK READING (:WAV:MODE RAW, "Mode 2")
    %     The scope must be STOPped. You set :WAV:STAR/:WAV:STOP for every
    %     chunk and read it back; per the manual no RESet/BEGin/END and no
    %     status polling are needed.
    %     Max points per chunk: BYTE 250000, WORD 125000, ASCii 15625.
    %     -> get_wavMemory(...,'method','BLOCK')  / get_wavBlock
    %
    %     NOTE: measured on this lab's MSO2010A, block reading answers the
    %     first :WAV:DATA? with an EMPTY block, so the driver defaults to
    %     CONT. readMemoryBlock retries once after :WAV:RES / :WAV:BEG and
    %     then errors telling you to use CONT.
    %
    % On top of that the ACQUISITION mode itself (:ACQ:TYPE) can be
    % NORMal / AVERages / PEAK / HRESolution  -> set_AcqType, set_Averages.
    %
    % Binary data (BYTE/WORD) comes back as an IEEE-488.2 definite length
    % block "#9<9 digits><data>" followed by 0x0A, and the raw levels are
    % converted with  V = (level - YORigin - YREFerence) * YINCrement.
    % ---------------------------------------------------------------------

    properties
        con
        connection
    end

    properties (Constant, Access = private)
        % Table 2-1: max number of points readable in a single :WAV:DATA?
        MAXPTS = struct('BYTE', 250000, 'WORD', 125000, 'ASCii', 15625)
    end

    properties (Constant)
        % Catalogue of the measurements this model can report:
        %   {mnemonic, label, unit, kind}
        % kind 'chan' takes one channel, 'pair' takes two.
        %
        % This list exists because there is NO way to ask the instrument
        % which measurements are on screen: :MEASure:CLEar and
        % :MEASure:RECover address the five active items but have no query
        % form, and :MEASure:ITEM does not exist on this model. So the
        % caller picks what to read from here.
        MEASITEMS = { ...
            'VPP',  'Vpp',            'V',   'chan'
            'VMAX', 'Vmax',           'V',   'chan'
            'VMIN', 'Vmin',           'V',   'chan'
            'VAMP', 'Vamp',           'V',   'chan'
            'VTOP', 'Vtop',           'V',   'chan'
            'VBAS', 'Vbase',          'V',   'chan'
            'VAVG', 'Vavg',           'V',   'chan'
            'VRMS', 'Vrms',           'V',   'chan'
            'PVRM', 'Vrms (period)',  'V',   'chan'
            'OVER', 'Overshoot',      '',    'chan'
            'PRES', 'Preshoot',       '',    'chan'
            'PER',  'Period',         's',   'chan'
            'FREQ', 'Frequency',      'Hz',  'chan'
            'RTIM', 'Rise time',      's',   'chan'
            'FTIM', 'Fall time',      's',   'chan'
            'PWID', '+Width',         's',   'chan'
            'NWID', '-Width',         's',   'chan'
            'PDUT', '+Duty',          '%',   'chan'
            'NDUT', '-Duty',          '%',   'chan'
            'MAR',  'Area',           'Vs',  'chan'
            'MPAR', 'Area (period)',  'Vs',  'chan'
            'RPH',  'Rise phase',     'deg', 'pair'
            'FPH',  'Fall phase',     'deg', 'pair'
            'RDEL', 'Rise delay',     's',   'pair'
            'FDEL', 'Fall delay',     's',   'pair'
            }
    end

    methods
        function obj = RigolMSO2010A(adress,port)
            % Osc = OscRig.RigolMSO2010A                 % default IP
            % Osc = OscRig.RigolMSO2010A('10.160.101.164',5555)
            % Osc = OscRig.RigolMSO2010A(transport)      % already open
            %
            % The third form accepts any object that answers writeline /
            % readline / read / flush / NumBytesAvailable / Timeout: a
            % tcpclient, a visadev, or OscRig.FakeRigol for offline tests.
            arguments
                adress = "10.160.101.164"
                port double = 5555
            end

            if ischar(adress) || isstring(adress)
                obj.con = tcpclient(adress,port,"ConnectTimeout",10);
            else
                obj.con = adress;
            end
            obj.connection = true;
        end

        function v = toNumber(~,answer)
            % str2num pretende testo. Quando lo strumento non risponde,
            % readline rende un DOUBLE VUOTO e str2num muore con "Input
            % must be a character vector or string scalar", un messaggio
            % che non dice niente a chi lo legge. Qui una risposta mancante
            % diventa NaN, e chi chiama puo' accorgersene.
            txt = strtrim(char(answer));
            if isempty(txt)
                v = NaN;
                return
            end
            v = str2double(txt);
            if isnan(v)
                % liste separate da virgole, come il preambolo
                v = str2num(txt); %#ok<ST2NM>
            end
        end

        function answer = query_answer( obj, message)
            % SCPI e' un protocollo domanda-risposta: l'ingresso va svuotato
            % PRIMA di chiedere, cosi' quello che si legge e' la risposta
            % alla propria domanda.
            %
            % Senza questo, un solo byte rimasto da un trasferimento
            % precedente (il terminatore di un blocco binario arrivato in
            % ritardo, per esempio) sfasa di una posizione TUTTE le risposte
            % successive: le domande ricevono la risposta della precedente,
            % e la prima rimasta senza risposta vera aspetta il timeout.
            % Misurato in laboratorio: dopo una lettura dello schermo la GUI
            % leggeva "nessun canale acceso" a canali accesi, e restituiva
            % 1400 punti credendo di averne letti 7000.
            arguments
                obj
                message
            end

            try
                flush(obj.con,"input");
            catch
            end
            writeline(obj.con,message);
            answer = readline(obj.con);
        end

        function query( obj, message)

            arguments
                obj
                message
            end

            writeline(obj.con,message);

        end


        function response = get_idn ( obj)
            arguments
                obj
            end
            response = obj.query_answer('*IDN?');


        end
        function  set_run (obj, Verb)
            arguments
                obj
                Verb.channel double = 1
            end

            obj.query(':RUN');
        end
        function  set_stop (obj, Verb)
            arguments
                obj
                Verb.channel double = 1
            end

            obj.query(':STOP');
        end
        function  set_single (obj, Verb)
            arguments
                obj
                Verb.channel double = 1
            end

            obj.query(':SINGLE');
        end

        % =================================================================
        %  ACQUISITION SETUP  (:ACQuire)
        % =================================================================

        function  set_AcqType (obj, Verb)
            % Sample acquisition mode, manual 2-13.
            %   NORMal      - equally spaced samples (default)
            %   AVERages    - average of :ACQ:AVER acquisitions, needs a
            %                 stable trigger; lowers random noise
            %   PEAK        - min/max envelope, catches narrow glitches
            %   HRESolution - averages neighbouring points, extra vertical
            %                 resolution
            arguments
                obj
                Verb.type char{mustBeMember(Verb.type,{'NORMal','AVERages','PEAK', ...
                    'HRESolution','NORM','AVER','HRES'})} = 'NORMal'
            end

            obj.query([':ACQ:TYPE ',Verb.type]);

        end

        function  response = get_AcqType (obj)
            arguments
                obj
            end

            response = strtrim(char(obj.query_answer(':ACQ:TYPE?')));

        end

        function  set_Averages (obj, Verb)
            % Number of averages used by :ACQ:TYPE AVERages. Must be 2^n,
            % n = 1..13 (manual 2-11).
            arguments
                obj
                Verb.count double {mustBeMember(Verb.count, ...
                    [2 4 8 16 32 64 128 256 512 1024 2048 4096 8192])} = 2
            end

            obj.query([':ACQ:AVER ',num2str(Verb.count)]);

        end

        function  response = get_Averages (obj)
            arguments
                obj
            end

            response = str2double(obj.query_answer(':ACQ:AVER?'));

        end

        function  set_AntiAlias (obj, Verb)
            arguments
                obj
                Verb.state char{mustBeMember(Verb.state,{'ON','OFF'})} = 'OFF'
            end

            obj.query([':ACQ:AALias ',Verb.state]);

        end

        function  response = get_AntiAlias (obj)
            arguments
                obj
            end

            response = str2double(obj.query_answer(':ACQ:AALias?'));

        end

        % =================================================================
        %  TRIGGER  (needed to synchronise a memory acquisition)
        % =================================================================

        function  set_TrigSweep (obj, Verb)
            arguments
                obj
                Verb.sweep char{mustBeMember(Verb.sweep, ...
                    {'AUTO','NORMal','SINGle','NORM','SING'})} = 'AUTO'
            end

            obj.query([':TRIG:SWE ',Verb.sweep]);

        end

        function  response = get_TrigSweep (obj)
            arguments
                obj
            end

            response = strtrim(char(obj.query_answer(':TRIG:SWE?')));

        end

        function  response = get_TrigStatus (obj)
            % Returns TD, WAIT, RUN, AUTO or STOP (manual 2-288).
            arguments
                obj
            end

            response = strtrim(char(obj.query_answer(':TRIG:STAT?')));

        end

        function  ok = wait_TrigStatus (obj, Verb)
            % Poll :TRIG:STAT? until it reaches `status` or `timeout` expires.
            arguments
                obj
                Verb.status char = 'STOP'
                Verb.timeout double = 10
                Verb.poll double = 0.05
            end

            ok = false;
            t0 = tic;
            while toc(t0) < Verb.timeout
                if strcmpi(obj.get_TrigStatus(),Verb.status)
                    ok = true;
                    return
                end
                pause(Verb.poll);
            end

        end

        function  set_TrigEdge (obj, Verb)
            % Edge trigger: type, source, slope and level in one call.
            arguments
                obj
                Verb.source char{mustBeMember(Verb.source, ...
                    {'CHANnel1','CHANnel2','EXT','ACLine'})} = 'CHANnel1'
                Verb.slope char{mustBeMember(Verb.slope, ...
                    {'POSitive','NEGative','RFALl'})} = 'POSitive'
                Verb.level double = 0
            end

            obj.query(':TRIG:MODE EDGE');
            obj.query([':TRIG:EDG:SOUR ',Verb.source]);
            obj.query([':TRIG:EDG:SLOP ',Verb.slope]);
            obj.query([':TRIG:EDG:LEV ',num2str(Verb.level)]);

        end

        function  response = get_TrigEdgeLevel (obj)
            arguments
                obj
            end

            response = str2double(obj.query_answer(':TRIG:EDG:LEV?'));

        end

        % =================================================================
        %  WAVEFORM READING
        % =================================================================

        function  pre = get_wavPreamble (obj)
            % :WAV:PRE? decoded into a struct (manual 2-374). One query
            % instead of the six separate XINC/XOR/.../YREF queries.
            arguments
                obj
            end

            v = sscanf(strtrim(char(obj.query_answer(':WAV:PRE?'))),'%f,');
            if numel(v) < 10
                error('RigolMSO2010A:preamble', ...
                    ':WAVeform:PREamble? returned %d values instead of 10.',numel(v));
            end
            pre = struct( ...
                'format',     v(1), ...   % 0 BYTE, 1 WORD, 2 ASC
                'type',       v(2), ...   % 0 NORM, 1 MAX, 2 RAW
                'points',     v(3), ...
                'count',      v(4), ...
                'xincrement', v(5), ...
                'xorigin',    v(6), ...
                'xreference', v(7), ...
                'yincrement', v(8), ...
                'yorigin',    v(9), ...
                'yreference', v(10));

        end

        function  data = get_wav (obj, Verb)
            % Screen waveform (1400 points) in ASCii - the historical method.
            % mode 'RAW' is forwarded to get_wavMemory, which is the only
            % correct way of reading the internal memory.
            arguments
                obj
                Verb.channel = 1
                Verb.mode char{mustBeMember(Verb.mode,{'NORM', 'RAW', 'MAX'})} = 'NORM'
            end

            ch = obj.channelNumber(Verb.channel);
            if strcmp(Verb.mode,'RAW')
                data = obj.get_wavMemory('channel',ch,'format','ASCii');
                return
            end

            obj.query([':WAV:SOUR CHAN',num2str(ch)]);
            obj.query([':WAV:MODE ',Verb.mode]);
            obj.query(':WAV:FORM ASCii');
            % a previous memory read may have left :WAV:STAR/:WAV:STOP on a
            % sub-range; put them back on the whole screen record
            obj.query(':WAV:STAR 1');
            obj.query(':WAV:STOP 1400');
            data(:,2) = obj.read_asciiBlock()';
            toff = obj.get_wavXOrigin;
            Dt = obj.get_wavXincrement;
            % the first sample sits exactly on XORigin
            data(:,1) = (0:numel(data(:,2))-1)'*Dt + toff;

        end

        function  data = get_wavScreen (obj, Verb)
            % Screen waveform read as BYTE/WORD instead of ASCii: same 1400
            % points but a fraction of the traffic, so this is the one to use
            % inside a frequency sweep.
            arguments
                obj
                Verb.channel = 1
                Verb.format char{mustBeMember(Verb.format,{'BYTE','WORD','ASCii'})} = 'BYTE'
                Verb.mode char{mustBeMember(Verb.mode,{'NORM','MAX'})} = 'NORM'
            end

            obj.query([':WAV:SOUR CHAN',num2str(obj.channelNumber(Verb.channel))]);
            obj.query([':WAV:MODE ',Verb.mode]);
            obj.query([':WAV:FORM ',Verb.format]);
            obj.query(':WAV:STAR 1');
            obj.query(':WAV:STOP 1400');
            pre = obj.get_wavPreamble();

            if strcmp(Verb.format,'ASCii')
                volts = obj.read_asciiBlock()';
            else
                flush(obj.con,"input");
                writeline(obj.con,':WAV:DATA?');
                volts = obj.raw2volts(obj.read_binaryBlock(),Verb.format,pre);
            end

            data = zeros(numel(volts),2);
            data(:,1) = (0:numel(volts)-1)'*pre.xincrement + pre.xorigin;
            data(:,2) = volts(:);

        end

        function  data = get_wavMemory (obj, Verb)
            % Read the waveform from the INTERNAL MEMORY (:WAV:MODE RAW).
            %
            %   data = Osc.get_wavMemory('channel',1, ...
            %                            'method','BLOCK', ...   % or 'CONT'
            %                            'format','BYTE', ...    % BYTE|WORD|ASCii
            %                            'start',1,'stop',[]);   % [] = whole memory
            %
            % data(:,1) = time [s], data(:,2) = voltage [V].
            %
            % The scope is stopped first; pass 'stopFirst',false when you
            % already triggered a single acquisition yourself.
            arguments
                obj
                Verb.channel = 1
                Verb.method char{mustBeMember(Verb.method,{'CONT','BLOCK'})} = 'CONT'
                Verb.format char{mustBeMember(Verb.format,{'BYTE','WORD','ASCii'})} = 'BYTE'
                Verb.start double = 1
                Verb.stop double = []
                Verb.stopFirst (1,1) logical = true
                Verb.resumeRun (1,1) logical = false
                Verb.timeout double = 60
                Verb.verbose (1,1) logical = false
            end

            ch = obj.channelNumber(Verb.channel);
            oldTimeout = obj.con.Timeout;
            obj.con.Timeout = Verb.timeout;
            restore = onCleanup(@() obj.restoreTimeout(oldTimeout)); %#ok<*NASGU>

            % 'resumeRun' rimette l'oscilloscopio in RUN uscendo, anche se
            % la lettura va in errore. Leggendo piu' canali della STESSA
            % acquisizione lascialo false su tutte le letture tranne
            % l'ultima, altrimenti la memoria viene sovrascritta in mezzo.
            if Verb.resumeRun
                resumer = onCleanup(@() obj.query(':RUN'));
            end

            % --- S1: the internal memory is readable only in STOP state ---
            if Verb.stopFirst
                obj.query(':STOP');
                obj.wait_TrigStatus('status','STOP','timeout',5);
            end

            % --- S2..S4: source, RAW mode, return format ------------------
            obj.query([':WAV:SOUR CHAN',num2str(ch)]);
            obj.query(':WAV:MODE RAW');
            obj.query([':WAV:FORM ',Verb.format]);

            % --- how many points are actually in memory -------------------
            lastPt = Verb.stop;
            if isempty(lastPt)
                lastPt = obj.get_recordLength();
            end
            firstPt = max(1,round(Verb.start));
            lastPt  = round(lastPt);
            if lastPt < firstPt
                error('RigolMSO2010A:range', ...
                    'stop (%d) is before start (%d).',lastPt,firstPt);
            end
            % --- what the instrument actually accepts ---------------------
            % :ACQ:MDEPth? reports the configured depth, which is not always
            % the range that can be read back: with some acquisition types
            % the usable record is shorter. Asking for more than that can
            % return an empty block, so the range is set and then read back,
            % and the accepted value is used.
            obj.query([':WAV:STAR ',num2str(firstPt)]);
            obj.query([':WAV:STOP ',num2str(lastPt)]);
            gotStop = obj.get_wavStopIdx();
            if ~isempty(gotStop) && ~isnan(gotStop) && ...
                    gotStop >= firstPt && gotStop < lastPt
                warning('RigolMSO2010A:depthClamped', ...
                    ['Chiesti i punti %d..%d ma lo strumento accetta fino a %d: ', ...
                     'leggo quelli.'],firstPt,lastPt,gotStop);
                lastPt = gotStop;
            end

            nTotal = lastPt - firstPt + 1;

            % --- time base and vertical scaling ---------------------------
            [t0,Dt] = obj.timeBase(firstPt,lastPt);
            pre = obj.get_wavPreamble();

            if Verb.verbose
                fprintf('CH%d: %d points, %s, %s reading, dt = %g s\n', ...
                    ch,nTotal,Verb.format,Verb.method,Dt);
            end

            % --- the actual transfer --------------------------------------
            switch Verb.method
                case 'BLOCK'
                    volts = obj.readMemoryBlock(firstPt,lastPt,Verb.format,pre,Verb.verbose);
                case 'CONT'
                    volts = obj.readMemoryCont(firstPt,lastPt,Verb.format,pre,Verb.verbose);
            end

            n = numel(volts);
            if n ~= nTotal
                warning('RigolMSO2010A:shortRead', ...
                    'Asked for %d points, got %d.',nTotal,n);
            end

            data = zeros(n,2);
            data(:,1) = t0 + (0:n-1)'*Dt;
            data(:,2) = volts(:);

        end

        function  data = get_wavBlock (obj, Verb)
            % Block reading of the internal memory (manual "Mode 2").
            arguments
                obj
                Verb.channel = 1
                Verb.format char{mustBeMember(Verb.format,{'BYTE','WORD','ASCii'})} = 'WORD'
                Verb.start double = 1
                Verb.stop double = []
                Verb.resumeRun (1,1) logical = false
                Verb.verbose (1,1) logical = false
            end

            data = obj.get_wavMemory('channel',Verb.channel,'method','BLOCK', ...
                'format',Verb.format,'start',Verb.start,'stop',Verb.stop, ...
                'resumeRun',Verb.resumeRun,'verbose',Verb.verbose);

        end

        function  data = get_wavCont (obj, Verb)
            % Continuous reading of the internal memory (manual "Mode 1").
            arguments
                obj
                Verb.channel = 1
                Verb.format char{mustBeMember(Verb.format,{'BYTE','WORD','ASCii'})} = 'BYTE'
                Verb.start double = 1
                Verb.stop double = []
                Verb.resumeRun (1,1) logical = false
                Verb.verbose (1,1) logical = false
            end

            data = obj.get_wavMemory('channel',Verb.channel,'method','CONT', ...
                'format',Verb.format,'start',Verb.start,'stop',Verb.stop, ...
                'resumeRun',Verb.resumeRun,'verbose',Verb.verbose);

        end

        function  data = acquire_single (obj, Verb)
            % Arm a single acquisition, wait for the trigger, then download
            % the whole internal memory. This is the deep-memory equivalent
            % of get_wav: one shot, full sample rate.
            arguments
                obj
                Verb.channel = 1
                Verb.method char{mustBeMember(Verb.method,{'BLOCK','CONT'})} = 'BLOCK'
                Verb.format char{mustBeMember(Verb.format,{'BYTE','WORD','ASCii'})} = 'BYTE'
                Verb.timeout double = 10
                Verb.verbose (1,1) logical = false
            end

            obj.set_TrigSweep('sweep','SINGle');
            obj.query(':SINGle');
            if ~obj.wait_TrigStatus('status','STOP','timeout',Verb.timeout)
                error('RigolMSO2010A:noTrigger', ...
                    'No trigger within %g s (status is %s).', ...
                    Verb.timeout,obj.get_TrigStatus());
            end

            data = obj.get_wavMemory('channel',Verb.channel,'method',Verb.method, ...
                'format',Verb.format,'stopFirst',false,'verbose',Verb.verbose);

        end

        function  data = get_wavCSV (obj, Verb)
            arguments
                obj
                Verb.channel char{mustBeMember(Verb.channel,{'1', '2', 'ALL'})} = 'ALL'
                Verb.pathName char = 'myfile.csv'
                Verb.plt char{mustBeMember(Verb.plt,{'ON', 'OFF'})} = 'ON'
            end
            switch Verb.channel
                case {'1','2'}


                    data = obj.get_wav("channel",str2double(Verb.channel));
                    Dt = data(2,1) - data(1,1);
                    t0 = data(1,1) - Dt;
                    fid = fopen(Verb.pathName,'w');
                    fprintf(fid,'Start(s),%d\n',t0);
                    fprintf(fid,'Increment(s),%d\n',Dt);
                    fprintf(fid,'CH%d(V)\n',str2double(Verb.channel));
                    for k = 1:length(data(:,2))
                        fprintf(fid,'%d\n',data(k,2));
                    end
                    fclose(fid);

                    if strcmp(Verb.plt,'ON')

                        figure()
                        plot(data(:,1),data(:,2))
                        xlabel('Time [s]');
                        ylabel('Voltage [V]');

                    end

                case 'ALL'
                    dataChannel1 = obj.get_wav("channel",1);
                    pause(0);
                    dataChannel2 = obj.get_wav("channel",2);
                    Dt = dataChannel1(2,1) - dataChannel1(1,1);
                    t0 = dataChannel1(1,1) - Dt;
                    fid = fopen(Verb.pathName,'w');
                    fprintf(fid,'Start(s),%d\n',t0);
                    fprintf(fid,'Increment(s),%d\n',Dt);
                    fprintf(fid,'CH1(V),CH2(V)\n');
                    for k = 1:length(dataChannel1(:,2))
                        fprintf(fid,'%d,%d\n',dataChannel1(k,2),dataChannel2(k,2));
                    end
                    fclose(fid);
                    data = [dataChannel1,dataChannel2(:,2)];
                    if strcmp(Verb.plt,'ON')

                        figure()
                        plot(dataChannel1(:,1),dataChannel1(:,2))
                        hold on
                        plot(dataChannel2(:,1),dataChannel2(:,2))
                        xlabel('Time [s]');
                        ylabel('Voltage [V]');
                        legend('Channel 1', 'Channel 2');

                    end


            end

        end

        function  response = get_TimeScale (obj)
            arguments
                obj
            end

            response = obj.toNumber(obj.query_answer(':TIM:MAIN:SCAL?'));

        end

        function  response = get_startPointunit (obj)
            arguments
                obj
            end

            response = obj.toNumber(obj.query_answer(':FUNCtion:WANalyze:SETup:SSTart?'));

        end

        function  response = get_wavStartIdx (obj)
            arguments
                obj
            end

            response = obj.toNumber(obj.query_answer(':WAVeform:STARt?'));

        end

        function  response = get_wavStopIdx (obj)
            arguments
                obj
            end

            response = obj.toNumber(obj.query_answer(':WAVeform:STOP?'));

        end

        function  set_wavPoints (obj, Verb)
            % :WAV:POIN - number of points returned by the next :WAV:DATA?
            % (NORM 1..1400, MAX 1..points on screen, RAW 1..memory depth)
            arguments
                obj
                Verb.points double = 1400
            end

            obj.query([':WAV:POIN ',num2str(round(Verb.points))]);

        end

        function  response = get_wavPoints (obj)
            arguments
                obj
            end

            response = str2double(obj.query_answer(':WAV:POIN?'));

        end

        function  response = get_samplerate (obj)
            arguments
                obj
            end

            response = obj.toNumber(obj.query_answer(':ACQuire:SRATe?'));

        end

        function  response = get_wavInfoAll (obj)
            arguments
                obj
            end

            response = obj.toNumber(obj.query_answer(':WAVeform:PREamble?'));

        end

        function  response = get_wavXOrigin (obj)
            arguments
                obj
            end

            response = obj.toNumber(obj.query_answer(':WAVeform:XORigin?'));

        end

        function  response = get_wavYOrigin (obj)
            arguments
                obj
            end

            response = obj.toNumber(obj.query_answer(':WAVeform:YORigin?'));

        end

        function  response = get_wavXincrement (obj)
            arguments
                obj
            end

            response = obj.toNumber(obj.query_answer(':WAVeform:XINCrement?'));

        end

        function  response = get_wavYincrement (obj)
            arguments
                obj
            end

            response = obj.toNumber(obj.query_answer(':WAVeform:YINCrement?'));

        end

        function  response = get_wavXref (obj)
            arguments
                obj
            end

            response = obj.toNumber(obj.query_answer(':WAVeform:XREFerence?'));

        end

        function  response = get_wavYref (obj)
            arguments
                obj
            end

            response = obj.toNumber(obj.query_answer(':WAVeform:YREFerence?'));

        end

        function  set_TimeScale (obj, Verb)
            arguments
                obj
                % add others
                Verb.scale char = '1'
            end

            obj.query([':TIM:MAIN:SCAL ',Verb.scale]);

        end

        function  setVerticalScale (obj, Verb)
            arguments
                obj
                % add others
                Verb.channel1 double = 1
                Verb.scale double = 5
            end
           obj.query([':CHAN',num2str(Verb.channel1),':SCAL ',num2str(Verb.scale)]);

        end

       % :CHANnel<n>:OFFSet <offset>

       function  setVerticalOffset (obj, Verb)
            arguments
                obj
                % add others
                Verb.channel1 double = 1
                Verb.offset double = 0
            end
           obj.query([':CHAN',num2str(Verb.channel1),':OFF ',num2str(Verb.offset)]);

        end

        function  response = getVerticalScale (obj, Verb)
            arguments
                obj
                Verb.channel1 double = 1
            end

            response = str2double(obj.query_answer([':CHAN',num2str(Verb.channel1),':SCAL?']));

        end

        function  response = getVerticalOffset (obj, Verb)
            arguments
                obj
                Verb.channel1 double = 1
            end

            response = str2double(obj.query_answer([':CHAN',num2str(Verb.channel1),':OFFS?']));

        end

        function  set_ChannelDisplay (obj, Verb)
            % Turning a channel off gives the other one the interleaved
            % memory depth and sample rate (twice the non-interleave value).
            arguments
                obj
                Verb.channel double = 1
                Verb.state char{mustBeMember(Verb.state,{'ON','OFF'})} = 'ON'
            end

            obj.query([':CHAN',num2str(Verb.channel),':DISP ',Verb.state]);

        end

        function  response = get_ChannelDisplay (obj, Verb)
            arguments
                obj
                Verb.channel double = 1
            end

            response = str2double(obj.query_answer([':CHAN',num2str(Verb.channel),':DISP?']));

        end


        function  response = get_PhaseRP (obj, Verb)
            arguments
                obj
                Verb.channel1 double = 1
                Verb.channel2 double = 2
            end

            response = obj.toNumber(obj.query_answer([':MEAS:RPH? ','CHAN',num2str(Verb.channel1),',CHAN',num2str(Verb.channel2)]));

        end

        function  response = get_Vpp (obj, Verb)
            arguments
                obj
                Verb.channel1 double = 1
            end

            response = obj.toNumber(obj.query_answer([':MEAS:VPP? ','CHAN',num2str(Verb.channel1)]));

        end

        function  save_csv (obj, Verb)
            arguments
                obj
                % add others
                Verb.name = 'S:\namefile.csv'
            end
            obj.query([':SAVE:FORM ','CSV']);
            obj.query([':SAVE:CSV ',Verb.name]);

        end

        function  response = get_MemoryDepth (obj)
            % Memory depth in points, or NaN when the instrument answers
            % with the string "AUTO".
            arguments
                obj
            end

            response = str2double(strtrim(char(obj.query_answer(':ACQ:MDEP?'))));

        end

        function  set_MemoryDepth (obj,Verb)
            % Full range from the manual (2-12):
            %   one channel on  (interleave): AUTO 14000 140000 1400000 14000000 56000000
            %   two channels on             : AUTO  7000  70000  700000  7000000 28000000
            % The 56M/28M values need the extended memory option.
            arguments
                obj
                Verb.depth char{mustBeMember(Verb.depth,{'AUTO', ...
                    '7000','70000','700000','7000000','28000000', ...
                    '14000','140000','1400000','14000000','56000000'})} = 'AUTO'
            end

            obj.query([':ACQ:MDEP ',Verb.depth]);


        end

        function  [code,message] = get_error (obj)
            % :SYSTem:ERRor[:NEXT]? - estrae un errore dalla coda (manuale
            % 2-261). Risponde "<numero>,<testo>"; codice 0 = coda vuota.
            % E' lo strumento stesso a dire quale comando ha rifiutato,
            % per esempio quando a schermo compare "parameters overranges".
            arguments
                obj
            end

            raw = strtrim(char(obj.query_answer(':SYST:ERR?')));
            parts = strsplit(raw,',');
            code = str2double(parts{1});
            if numel(parts) > 1
                message = strtrim(erase(strjoin(parts(2:end),','),'"'));
            else
                message = '';
            end

        end

        function  errors = check_errors (obj, Verb)
            % Svuota la coda errori. Da chiamare dopo un blocco di comandi
            % per sapere quale e' stato rifiutato.
            arguments
                obj
                Verb.maxRead double = 20
                Verb.warn (1,1) logical = true
            end

            errors = struct('code',{},'message',{});
            for k = 1:Verb.maxRead
                [code,message] = obj.get_error();
                if isnan(code) || code == 0
                    break
                end
                errors(end+1) = struct('code',code,'message',message); %#ok<AGROW>
                if Verb.warn
                    warning('RigolMSO2010A:scpiError','%d, %s',code,message);
                end
            end

        end

        function  clear_display (obj)
            % :CLEar - cancella le forme d'onda a schermo. Sullo strumento
            % fa come il tasto CLEAR, quindi riavvia anche l'accumulo della
            % media (:ACQ:TYPE AVERages): va mandato prima di aspettare che
            % la media si assesti, altrimenti si eredita l'accumulo vecchio.
            arguments
                obj
            end

            obj.query(':CLEar');

        end

        function  clear_measurements (obj, Verb)
            % :MEASure:CLEar - wipe the measurement items shown on screen.
            %
            %   Osc.clear_measurements()            % tutte
            %   Osc.clear_measurements('item','ITEM3')
            %
            % The instrument keeps the last FIVE enabled items on the
            % display (manual 2-154): clearing them all and then querying
            % only the ones you want leaves exactly those on screen.
            % Note that :MEASure:CLEar has no query form, so there is no
            % way to read back what was there before wiping it.
            arguments
                obj
                Verb.item char {mustBeMember(Verb.item, ...
                    {'ALL','ITEM1','ITEM2','ITEM3','ITEM4','ITEM5'})} = 'ALL'
            end

            obj.query([':MEAS:CLE ',Verb.item]);

        end

        function  m = get_measurements (obj, Verb)
            % Read the standard measurements for the given channels.
            %
            %   m = Osc.get_measurements('channels',[1 2])
            %
            % Returns a struct array with fields name, value, unit, source.
            % An invalid measurement comes back as 9.9e37 from the
            % instrument (manual 2-210) and is reported here as NaN.
            %
            % NOTE: there is no SCPI command on this model to ask WHICH
            % measurements are currently shown on the screen - :MEASure:ITEM
            % does not exist here. And per the manual, querying an item also
            % ENABLES that measurement on the display. So this reads a fixed
            % standard set and, as a side effect, turns those measurements on.
            arguments
                obj
                Verb.channels double = 1
                Verb.items = {}          % {} = every item in MEASITEMS
            end

            cat = obj.MEASITEMS;
            if ~isempty(Verb.items)
                wanted = upper(cellstr(Verb.items));
                keep = ismember(cat(:,1),wanted);
                unknown = setdiff(wanted,cat(:,1));
                if ~isempty(unknown)
                    error('RigolMSO2010A:measItem', ...
                        'Misura sconosciuta: %s. Vedi OscRig.RigolMSO2010A.MEASITEMS.', ...
                        strjoin(unknown,', '));
                end
                cat = cat(keep,:);
            end

            isPair = strcmp(cat(:,4),'pair');
            m = struct('name',{},'value',{},'unit',{},'source',{});

            % per-channel items
            chanRows = find(~isPair);
            for c = Verb.channels(:)'
                src = sprintf('CHAN%d',obj.channelNumber(c));
                for k = chanRows(:)'
                    m(end+1) = struct( ...                       %#ok<AGROW>
                        'name',   cat{k,2}, ...
                        'value',  obj.measureItem(cat{k,1},src), ...
                        'unit',   cat{k,3}, ...
                        'source', src);
                end
            end

            % phase and delay only make sense between two channels
            if any(isPair) && numel(Verb.channels) >= 2
                a = sprintf('CHAN%d',obj.channelNumber(Verb.channels(1)));
                b = sprintf('CHAN%d',obj.channelNumber(Verb.channels(2)));
                for k = find(isPair)'
                    m(end+1) = struct( ...                       %#ok<AGROW>
                        'name',   cat{k,2}, ...
                        'value',  obj.measureItem(cat{k,1},[a,',',b]), ...
                        'unit',   cat{k,3}, ...
                        'source', [a,'-',b]);
                end
            end

        end

        function  txt = get_setupReport (obj, Verb)
            % Instrument settings as text, in the same layout the scope
            % itself writes next to a CSV export.
            %
            %   txt = Osc.get_setupReport()
            %   txt = Osc.get_setupReport('measurements',true,'channels',[1 2])
            arguments
                obj
                Verb.measurements (1,1) logical = false
                Verb.channels double = [1 2]
                Verb.measureItems = {}   % {} = every item in MEASITEMS
            end

            L = {};
            L{end+1} = 'DSO VERTICAL SYSTEM ';
            for c = [1 2]
                L{end+1} = sprintf('CHANNEL %d ',c);                      %#ok<AGROW>
                L{end+1} = sprintf('Scale(V/div): %.6e ', ...             %#ok<AGROW>
                    obj.getVerticalScale('channel1',c));
                L{end+1} = sprintf('Coupling: %s ',obj.get_Coupling('channel',c));  %#ok<AGROW>
                L{end+1} = sprintf('Impedance(Ohm): %s ', ...             %#ok<AGROW>
                    obj.get_Impedance('channel',c));
                L{end+1} = sprintf('Probe Ratio: %gX ', ...               %#ok<AGROW>
                    obj.get_ProbeRatio('channel',c));
            end

            L{end+1} = '';
            L{end+1} = 'DSO HORIZONTAL SYSTEM ';
            L{end+1} = sprintf('Time Scale(s/div): %.6e ',obj.get_TimeScale());
            L{end+1} = sprintf('Time Offset(s): %.6e ',obj.get_TimeOffset());

            L{end+1} = '';
            L{end+1} = 'DSO ACQUIRE SYSTEM ';
            acqType = obj.get_AcqType();
            L{end+1} = sprintf('Acquire Type: %s ',acqType);
            if startsWith(upper(acqType),'AVER')
                % il numero di medie conta per interpretare i dati: senza
                % questa riga il file non dice quanto rumore e' stato tolto
                L{end+1} = sprintf('Averages: %d ',obj.get_Averages());
            end
            L{end+1} = sprintf('Sampling Rate(Sa/s): %.5e ',obj.get_samplerate());

            L{end+1} = '';
            L{end+1} = 'DSO TRIGGER SYSTEM ';
            L{end+1} = sprintf('Sweep: %s ',obj.get_TrigSweep());
            mode = obj.get_TrigMode();
            L{end+1} = sprintf('Type: %s ',mode);
            L{end+1} = sprintf('Source: %s ',obj.get_TrigSource(mode));
            L{end+1} = sprintf('Level(V): %.6e ',obj.get_TrigLevel(mode));

            if Verb.measurements
                L{end+1} = '';
                L{end+1} = 'DSO MEASUREMENTS ';
                L{end+1} = ['(there is no SCPI query for the items shown on ', ...
                    'screen, so these are the items that were selected, ', ...
                    'read at scan time) '];
                m = obj.get_measurements('channels',Verb.channels, ...
                    'items',Verb.measureItems);
                lastSrc = '';
                for k = 1:numel(m)
                    if ~strcmp(m(k).source,lastSrc)
                        lastSrc = m(k).source;
                        L{end+1} = sprintf('%s ',lastSrc);                %#ok<AGROW>
                    end
                    if isnan(m(k).value)
                        L{end+1} = sprintf('%s: n/a ',m(k).name);         %#ok<AGROW>
                    else
                        L{end+1} = sprintf('%s: %.6e %s', ...             %#ok<AGROW>
                            m(k).name,m(k).value,m(k).unit);
                    end
                end
            end

            txt = strjoin(L,newline);

        end

        function  response = get_Coupling (obj, Verb)
            % :CHANnel<n>:COUPling? returns AC, DC or GND (manual 2-83).
            arguments
                obj
                Verb.channel = 1
            end

            response = strtrim(char(obj.query_answer( ...
                [':CHAN',num2str(obj.channelNumber(Verb.channel)),':COUP?'])));

        end

        function  response = get_Impedance (obj, Verb)
            % :CHANnel<n>:IMPedance? returns OMEG (1 Mohm) or FIFT (50 ohm),
            % manual 2-84; reported here as "1M" or "50".
            arguments
                obj
                Verb.channel = 1
            end

            raw = strtrim(char(obj.query_answer( ...
                [':CHAN',num2str(obj.channelNumber(Verb.channel)),':IMP?'])));
            switch upper(raw)
                case {'OMEG','OMEGA'}
                    response = '1M';
                case {'FIFT','FIFTY'}
                    response = '50';
                otherwise
                    response = raw;
            end

        end

        function  response = get_ProbeRatio (obj, Verb)
            arguments
                obj
                Verb.channel = 1
            end

            response = str2double(obj.query_answer( ...
                [':CHAN',num2str(obj.channelNumber(Verb.channel)),':PROB?']));

        end

        function  response = get_TimeOffset (obj)
            % :TIMebase[:MAIN]:OFFSet? (manual 2-275)
            arguments
                obj
            end

            response = str2double(obj.query_answer(':TIM:MAIN:OFFS?'));

        end

        function  response = get_TrigMode (obj)
            % :TRIGger:MODE? - EDGE, PULS, RUNT, ... (manual 2-287)
            arguments
                obj
            end

            response = strtrim(char(obj.query_answer(':TRIG:MODE?')));

        end

        function  response = get_TrigSource (obj, mode)
            % The source command depends on the trigger type, so it is built
            % from the mnemonic the instrument reports.
            arguments
                obj
                mode char = ''
            end

            if isempty(mode)
                mode = obj.get_TrigMode();
            end
            try
                response = strtrim(char(obj.query_answer( ...
                    [':TRIG:',obj.trigKeyword(mode),':SOUR?'])));
            catch
                response = 'n/a';
            end

        end

        function  response = get_TrigLevel (obj, mode)
            arguments
                obj
                mode char = ''
            end

            if isempty(mode)
                mode = obj.get_TrigMode();
            end
            try
                response = str2double(obj.query_answer( ...
                    [':TRIG:',obj.trigKeyword(mode),':LEV?']));
            catch
                response = NaN;
            end
            if isempty(response)
                response = NaN;
            end

        end

        function  [depths,interleave,nOn] = get_validMemoryDepths (obj)
            % Which :ACQ:MDEPth values the instrument accepts RIGHT NOW.
            %
            % This depends on how many analog channels are DISPLAYED, not on
            % which one you read (manual 2-12):
            %   1 channel  -> interleave:     AUTO 14000 140000 1400000 14000000
            %   2 channels -> non-interleave: AUTO  7000  70000  700000  7000000
            % A value from the wrong set is silently ignored: the depth just
            % stays where it was. That is why asking for 14000 while CH2 is
            % still on leaves you with 70000.
            arguments
                obj
            end

            nOn = double(obj.get_ChannelDisplay('channel',1) > 0) + ...
                  double(obj.get_ChannelDisplay('channel',2) > 0);
            interleave = nOn < 2;

            if interleave
                depths = {'AUTO','14000','140000','1400000','14000000','56000000'};
            else
                depths = {'AUTO','7000','70000','700000','7000000','28000000'};
            end
        end

        function  n = get_recordLength (obj)
            % Number of points actually stored per acquisition.
            % :ACQ:MDEP? answers with a number on most firmware; when it
            % answers "AUTO" we let the instrument clamp an oversized
            % :WAV:STOP for us, which reports the real maximum.
            arguments
                obj
            end

            n = obj.get_MemoryDepth();
            if ~isnan(n) && n >= 1
                return
            end

            oldStart = obj.get_wavStartIdx();
            oldStop  = obj.get_wavStopIdx();
            obj.query(':WAV:STAR 1');
            obj.query(':WAV:STOP 56000000');
            n = str2double(obj.query_answer(':WAV:STOP?'));
            obj.query([':WAV:STOP ',num2str(oldStop)]);
            obj.query([':WAV:STAR ',num2str(oldStart)]);

            if isnan(n) || n < 1
                error('RigolMSO2010A:memDepth', ...
                    ['Cannot determine the record length. Set an explicit depth, ', ...
                     'e.g. Osc.set_MemoryDepth(''depth'',''14000'').']);
            end

        end


    end

    methods (Access = private)

        function v = measureItem(obj,item,source)
            % One :MEASure:<item>? query. The instrument answers 9.9e37 when
            % the measurement is not valid (manual 2-210): report NaN.
            try
                v = str2double(obj.query_answer([':MEAS:',item,'? ',source]));
            catch
                v = NaN;
                return
            end
            if isempty(v) || ~isscalar(v) || abs(v) > 9e36
                v = NaN;
            end
        end

        function [state,remaining] = parseWavStatus(~,status)
            % ":WAV:STAT?" -> "IDLE,14000" oppure "READ,0" (manuale 2-375).
            % Se la risposta non e' interpretabile si assume che ci siano
            % dati, cosi' si tenta la lettura invece di bloccarsi.
            tok = regexp(upper(strtrim(status)),'^(IDLE|READ)\s*,\s*(-?\d+)', ...
                'tokens','once');
            if numel(tok) == 2
                state = tok{1};
                remaining = str2double(tok{2});
            else
                state = 'READ';
                remaining = Inf;
            end
        end

        function kw = trigKeyword(~,mode)
            % :TRIGger:MODE? answers with the abbreviated keyword, which is
            % not always the one used in the sub-commands (EDGE -> EDG).
            switch upper(strtrim(mode))
                case 'EDGE'
                    kw = 'EDG';
                case ''
                    kw = 'EDG';
                otherwise
                    kw = upper(strtrim(mode));
            end
        end

        function n = channelNumber(~,value)
            % Accept 1, '1', "1", 'CHAN1', "CHANnel2" ... A bare char such as
            % '1' would otherwise be cast to its code point (49) by a double
            % argument validator and silently address a channel 49.
            if isnumeric(value)
                n = double(value);
            else
                txt = upper(strtrim(char(value)));
                n = str2double(erase(txt,{'CHANNEL','CHAN'}));
            end
            if ~isscalar(n) || ~ismember(n,[1 2])
                error('RigolMSO2010A:channel', ...
                    'Channel must be 1 or 2, got "%s".',char(string(value)));
            end
        end

        function restoreTimeout(obj,value)
            try
                obj.con.Timeout = value;
            catch
            end
        end

        function raw = read_binaryBlock(obj)
            % Read one IEEE-488.2 definite length block: #N<N digits><data>
            % followed by the 0x0A terminator (manual 2-366, and the MATLAB
            % demo at 3-11 which states the header is 11 bytes long).
            hdr = double(read(obj.con,2,'uint8'));
            if numel(hdr) < 2 || hdr(1) ~= double('#')
                error('RigolMSO2010A:tmcHeader', ...
                    'No TMC block header in the answer to :WAV:DATA? (got "%s").', ...
                    char(hdr));
            end
            nDigits = hdr(2) - double('0');
            nBytes  = str2double(char(read(obj.con,nDigits,'uint8')));
            if isnan(nBytes)
                error('RigolMSO2010A:tmcHeader','Unreadable TMC length field.');
            end

            raw = double(read(obj.con,nBytes,'uint8'));
            if numel(raw) ~= nBytes
                error('RigolMSO2010A:shortBlock', ...
                    'TMC block announced %d bytes, only %d arrived (raise the timeout).', ...
                    nBytes,numel(raw));
            end

            % Il blocco si chiude con 0x0A, e va consumato: se resta nel
            % buffer, la domanda successiva legge quello al posto della
            % propria risposta. L'attesa precedente era di un secondo fisso,
            % e su un collegamento a 100 Mbit via adattatore USB quel byte
            % arriva anche piu' tardi: lo si attende quindi quanto la
            % connessione concede, e se arriva qualcosa che NON e' il
            % terminatore si butta via il resto, perche' un residuo perso
            % costa meno di un residuo letto al posto di una risposta.
            limite = 2;
            try
                limite = max(2,min(obj.con.Timeout,10));
            catch
            end
            t0 = tic;
            while obj.con.NumBytesAvailable < 1 && toc(t0) < limite
                pause(0.001);
            end
            if obj.con.NumBytesAvailable >= 1
                ultimo = double(read(obj.con,1,'uint8'));
                if ultimo ~= 10 && obj.con.NumBytesAvailable > 0
                    try
                        flush(obj.con,"input");
                    catch
                    end
                end
            end
        end

        function v = read_asciiBlock(obj)
            % ASCii answers are comma separated volts; some firmware still
            % prefixes them with the #N<...> header, so strip it if present.
            s = strtrim(char(obj.query_answer(':WAV:DATA?')));
            if ~isempty(s) && s(1) == '#'
                nDigits = str2double(s(2));
                s = s(3+nDigits:end);
            end
            v = sscanf(s,'%f,')';
        end

        function volts = raw2volts(obj,raw,format,pre) %#ok<INUSL>
            % (level - YORigin - YREFerence) * YINCrement, manual 2-367.
            switch format
                case 'BYTE'
                    level = raw(:);
                case 'WORD'
                    if mod(numel(raw),2) ~= 0
                        error('RigolMSO2010A:wordAlign', ...
                            'WORD block has an odd number of bytes (%d).',numel(raw));
                    end
                    lo = raw(1:2:end);
                    hi = raw(2:2:end);
                    % the manual says only the low 8 bits carry data, so one
                    % of the two byte streams is all zeros; use that to pick
                    % the byte order instead of trusting con.ByteOrder.
                    if all(hi == 0)
                        level = lo(:);
                    elseif all(lo == 0)
                        level = hi(:);
                    else
                        level = lo(:) + 256*hi(:);
                    end
                otherwise
                    error('RigolMSO2010A:format','raw2volts does not handle %s.',format);
            end
            volts = (level - pre.yorigin - pre.yreference) * pre.yincrement;
        end

        function [t0,Dt] = timeBase(obj,firstPt,lastPt)
            % XORigin is documented as "the start time of the waveform data",
            % but firmware differs on whether that means the start of the
            % record or the current :WAV:STARt.
            Dt = obj.get_wavXincrement();

            % Reading the whole record (the normal case) the two readings
            % coincide, so the probe below is pure overhead: it would move
            % :WAV:STARt/:WAV:STOP around for nothing right before the
            % transfer. Skip it.
            if firstPt == 1
                t0 = obj.get_wavXOrigin();
                return
            end

            obj.query(':WAV:STAR 1');
            obj.query([':WAV:STOP ',num2str(lastPt)]);
            xorigAtOne = obj.get_wavXOrigin();

            obj.query([':WAV:STAR ',num2str(firstPt)]);
            xorigAtStart = obj.get_wavXOrigin();

            if abs(xorigAtStart - xorigAtOne) > 0.5*abs(Dt)
                t0 = xorigAtStart;                    % XORigin follows :WAV:STARt
            else
                t0 = xorigAtOne + (firstPt-1)*Dt;     % XORigin is the record origin
            end
        end

        function volts = readMemoryBlock(obj,firstPt,lastPt,format,pre,verbose)
            % Manual "Mode 2": chunk the range. The manual says RESet/BEGin/
            % END are not needed here, but on at least some firmware the
            % waveform engine stays idle and the first :WAV:DATA? comes back
            % as an empty block (#900000000). If that happens we start the
            % engine once and retry the same chunk; if it is still empty the
            % instrument does not support this mode and 'CONT' is the answer.
            chunk = obj.MAXPTS.(format);
            nTotal = lastPt - firstPt + 1;
            volts = zeros(nTotal,1);
            filled = 0;
            p = firstPt;
            engineStarted = false;

            while p <= lastPt
                pEnd = min(p + chunk - 1, lastPt);
                block = obj.readOneChunk(p,pEnd,format,pre);

                if isempty(block) && ~engineStarted
                    obj.query(':WAV:RES');
                    obj.query(':WAV:BEG');
                    engineStarted = true;
                    if verbose
                        fprintf('  empty block, starting the waveform engine and retrying\n');
                    end
                    block = obj.readOneChunk(p,pEnd,format,pre);
                end

                nb = min(numel(block),nTotal-filled);
                if nb == 0
                    if engineStarted
                        obj.query(':WAV:END');
                    end
                    if filled == 0
                        error('RigolMSO2010A:emptyBlock', ...
                            ['The instrument returned an empty block for points %d..%d. ', ...
                             'This firmware does not support block reading; use ', ...
                             'get_wavMemory(...,''method'',''CONT'') instead.'],p,pEnd);
                    end
                    warning('RigolMSO2010A:emptyBlock', ...
                        'Empty block at point %d after %d points, stopping.',p,filled);
                    break
                end
                volts(filled+1:filled+nb) = block(1:nb);
                filled = filled + nb;

                if verbose
                    fprintf('  block %d..%d -> %d points (%d/%d)\n', ...
                        p,pEnd,nb,filled,nTotal);
                end
                p = pEnd + 1;
            end

            if engineStarted
                obj.query(':WAV:END');
            end
            volts = volts(1:filled);
        end

        function block = readOneChunk(obj,p,pEnd,format,pre)
            obj.query([':WAV:STAR ',num2str(p)]);
            obj.query([':WAV:STOP ',num2str(pEnd)]);

            if strcmp(format,'ASCii')
                block = obj.read_asciiBlock()';
            else
                flush(obj.con,"input");
                writeline(obj.con,':WAV:DATA?');
                block = obj.raw2volts(obj.read_binaryBlock(),format,pre);
            end
        end

        function volts = readMemoryCont(obj,firstPt,lastPt,format,pre,verbose)
            % Manual "Mode 1": range set once, then RES / BEG / poll STAT? /
            % DATA? / END. The scope decides how big each returned slice is.
            nTotal = lastPt - firstPt + 1;
            obj.query([':WAV:STAR ',num2str(firstPt)]);
            obj.query([':WAV:STOP ',num2str(lastPt)]);
            obj.query(':WAV:RES');
            obj.query(':WAV:BEG');

            volts = zeros(nTotal,1);
            filled = 0;

            % :WAV:STAT? answers "<state>,<n>" and the two fields must be
            % read together:
            %   IDLE,n (n>0)  thread finished, n points waiting -> read them
            %   IDLE,0        finished -> one last :WAV:DATA? (S10) and out
            %   READ,n (n>0)  running, n points waiting         -> read them
            %   READ,0        running, NOTHING STAGED YET       -> wait
            % The last case is what deep memory does: the engine needs time
            % to stage the first slice, so an empty answer there means "not
            % ready", never "finished". Treating it as the end was returning
            % zero points for every depth above ~14000.
            % Su IDLE la procedura del manuale (2-364, S10) prescrive
            % comunque un'ultima :WAV:DATA?, e non distingue n = 0 da
            % n > 0. Si tenta una volta per ogni blocco arrivato: finche'
            % arrivano dati si continua, quando non ne arrivano piu' la
            % lettura e' chiusa davvero.
            stallLimit = 10;            % s senza progressi prima di arrendersi
            lastProgress = tic;
            finalTried = false;

            try
                while filled < nTotal
                    status = strtrim(char(obj.query_answer(':WAV:STAT?')));
                    [state,remaining] = obj.parseWavStatus(status);

                    if remaining == 0
                        if strcmp(state,'IDLE')
                            if finalTried
                                break                   % niente piu' da leggere
                            end
                            finalTried = true;          % S10: si prova a leggere
                        else
                            if toc(lastProgress) > stallLimit
                                error('RigolMSO2010A:stalled', ...
                                    ['Il motore di lettura resta su "%s" senza ', ...
                                     'fornire dati da %g s (letti %d di %d punti).'], ...
                                    status,stallLimit,filled,nTotal);
                            end
                            pause(0.05);                % sta preparando i dati
                            continue
                        end
                    end

                    if strcmp(format,'ASCii')
                        block = obj.read_asciiBlock()';
                    else
                        flush(obj.con,"input");
                        writeline(obj.con,':WAV:DATA?');
                        block = obj.raw2volts(obj.read_binaryBlock(),format,pre);
                    end

                    nb = min(numel(block),nTotal-filled);
                    if nb == 0
                        % lo stato prometteva dati ma il blocco e' vuoto:
                        % si riprova, salvo stallo prolungato
                        if toc(lastProgress) > stallLimit
                            break
                        end
                        pause(0.05);
                        continue
                    end

                    volts(filled+1:filled+nb) = block(1:nb);
                    filled = filled + nb;
                    lastProgress = tic;
                    finalTried = false;        % c'e' stato progresso

                    if verbose
                        fprintf('  %s -> %d points (%d/%d)\n',status,nb,filled,nTotal);
                    end
                end
            catch err
                obj.query(':WAV:END');
                rethrow(err);
            end

            obj.query(':WAV:END');
            volts = volts(1:filled);
        end

    end
end
